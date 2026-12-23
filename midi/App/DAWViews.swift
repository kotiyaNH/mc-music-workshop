import SwiftUI

// MARK: - 共用小件（M/S、电平表、dB）

func dbText(_ volume: Float) -> String {
    if volume <= 0.001 { return "-∞ dB" }
    return String(format: "%.1f dB", 20 * log10(Double(volume)))
}

struct MSButton: View {
    let label: String
    let active: Bool
    let activeColor: Color
    let pal: Palette
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 10, weight: .bold))
                // S 选中浅灰底配主文字（同安卓），绿字对比度不足
                .foregroundStyle(active
                    ? (label == "M" ? Color.white : pal.text)
                    : pal.secondary)
                .frame(width: 26, height: 20)
                .background(active
                    ? (label == "M" ? activeColor : pal.greenSoft)
                    : pal.panelAlt, in: Capsule())
                .overlay(Capsule().stroke(pal.border))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(label == "M" ? "静音" : "独奏")
    }
}

/// 分段电平表（纯绘制，level 0...1）；调用方负责局部刷新
struct SegmentMeter: View {
    let level: Double
    let pal: Palette
    var vertical = false
    var segments = 14

    var body: some View {
        Canvas { context, size in
            let lit = Int((min(1, max(0, level)) * Double(segments)).rounded())
            for i in 0..<segments {
                let color: Color = i >= segments - 2 ? pal.meterRed
                    : i >= segments - 4 ? pal.meterYellow : pal.meterGreen
                let rect: CGRect
                if vertical {
                    let h = size.height / CGFloat(segments)
                    rect = CGRect(x: 0, y: size.height - CGFloat(i + 1) * h + 1,
                                  width: size.width, height: max(1, h - 2))
                } else {
                    let w = size.width / CGFloat(segments)
                    rect = CGRect(x: CGFloat(i) * w + 0.5, y: 0,
                                  width: max(1, w - 1), height: size.height)
                }
                context.fill(Path(roundedRect: rect, cornerRadius: 1),
                             with: .color(i < lit ? color
                                          : pal.meterBG.opacity(0.9)))
            }
        }
    }
}

/// 单轨横向电平：独立观察 engine，只重绘这一小条（估算：活跃音符力度峰值）
struct TrackLevelMeterH: View {
    let channel: Int
    @EnvironmentObject private var engine: PlayerEngine
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let pal = Palette(isDark: scheme == .dark)
        let level = engine.isPlaying
            && !engine.effectiveMuted.contains(channel)
            ? (engine.parsed?.level(channel: channel, at: engine.position) ?? 0)
                * Double(engine.channelVolume(channel))
            : 0
        SegmentMeter(level: level, pal: pal)
    }
}

/// 单轨/Master 纵向电平（混音台）
struct TrackLevelMeterV: View {
    let channel: Int? // nil = Master（各轨峰值）
    @EnvironmentObject private var engine: PlayerEngine
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let pal = Palette(isDark: scheme == .dark)
        SegmentMeter(level: level, pal: pal, vertical: true, segments: 18)
    }
    private var level: Double {
        guard engine.isPlaying, let parsed = engine.parsed else { return 0 }
        if let channel {
            guard !engine.effectiveMuted.contains(channel) else { return 0 }
            return parsed.level(channel: channel, at: engine.position)
                * Double(engine.channelVolume(channel))
        }
        var peak = 0.0
        for info in parsed.channels
        where !engine.effectiveMuted.contains(info.channel) {
            peak = max(peak, parsed.level(channel: info.channel,
                                          at: engine.position)
                       * Double(engine.channelVolume(info.channel)))
        }
        return peak * Double(engine.masterVolume)
    }
}

// MARK: - 走带（58pt：播放控制 / LCD / 音色 / 导入曲库 + seek 条）

struct TransportView: View {
    @EnvironmentObject private var engine: PlayerEngine
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var soundFonts: SoundFontStore
    @EnvironmentObject private var ui: UIState
    @Environment(\.colorScheme) private var scheme
    @AppStorage("themeModeV3") private var themeModeRaw = ThemeMode.system.rawValue
    @State private var seekDragValue: Double?
    @State private var pulse = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var themeMode: ThemeMode {
        ThemeMode(rawValue: themeModeRaw) ?? .system
    }

    var body: some View {
        let pal = Palette(isDark: scheme == .dark)
        GeometryReader { geo in
            // 三档布局，任何宽度都不横向溢出/挤压截断：
            // 宽屏一行（桌面窗口）；窄屏三行（手机常驻 118pt）：
            // 播放键+LCD+主题 / 进度 / 循环·AB·音色；
            // 窄且矮（小桌面窗口）两行，只留播放+进度+主题，
            // 次级功能走菜单/设置，不硬塞。
            // 26.3.7：宽屏一行实测需约 980pt，640 阈值会把
            // 右侧模块挤出截断；不足改两行（播放+LCD / 循环+
            // 音色+演奏），任何宽度不横向截断。
            let narrow = geo.size.width < 980
            let tall = geo.size.height >= 100
            VStack(spacing: narrow ? 4 : 0) {
                HStack(spacing: narrow ? 6 : 8) {
                    if !narrow {
                        ModuleHeader(number: "01", title: "走带",
                                     pal: pal)
                            .fixedSize()
                    }
                    transportButtons(pal: pal, narrow: narrow,
                                     showLoopAB: !narrow)
                    lcd(pal: pal, narrow: narrow)
                        .layoutPriority(1)
                    if !narrow { speedTranspose(pal: pal) }
                    if !narrow { soundSwitch(pal: pal, narrow: false) }
                    Spacer(minLength: 2)
                    // 入口收敛：曲库/五线谱/混音台/导入在任务栏、
                    // 菜单条、手机顶栏/底栏已有，走带不再重复一排图标
                    // （旧版窄屏总宽远超屏宽，整行被挤压截断）。
                    iconButton(themeMode.icon,
                               label: "深浅模式：\(themeMode.label)，点按切换",
                               pal: pal) {
                        themeModeRaw = themeMode.next.rawValue
                    }
                }
                .padding(.horizontal, Layout.page)
                .frame(minHeight: 40)
                if narrow && tall {
                    HStack(spacing: 6) {
                        loopAB(pal: pal)
                        if geo.size.width >= 560 {
                            speedTranspose(pal: pal)
                        }
                        Spacer(minLength: 2)
                        soundSwitch(pal: pal, narrow: true)
                    }
                    .padding(.horizontal, Layout.page)
                    .frame(minHeight: 32)
                }
                if !narrow { Spacer(minLength: 0) }
                seekRow(pal: pal, narrow: narrow)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity,
                   alignment: narrow ? .center : .top)
            // 走带玻璃面：极光透出，不再纯黑条
            .background {
                RoundedRectangle(cornerRadius: 28,
                                 style: .continuous)
                    .fill(Color.white.opacity(
                        pal.isDark ? 0.10 : 0.34))
            }
            .overlay(RoundedRectangle(cornerRadius: 28,
                                      style: .continuous)
                .stroke(Color.white.opacity(
                    pal.isDark ? 0.20 : 0.52), lineWidth: 1))
            .padding(.horizontal, 12)
        }
    }

    private func transportButtons(pal: Palette, narrow: Bool,
                                  showLoopAB: Bool) -> some View {
        HStack(spacing: 3) {
            iconButton("backward.end.fill", label: "上一首", pal: pal) {
                engine.onPrevious?()
            }
            .keyboardShortcut(.upArrow, modifiers: [])
            Button { engine.togglePlay() } label: {
                Group {
                    if engine.isPreparing {
                        ProgressView()
                            .controlSize(.small)
                            .tint(pal.onAccent)
                    } else {
                        Image(systemName: engine.isPlaying
                              ? "pause.fill" : "play.fill")
                    }
                }
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(pal.onAccent)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 36, height: 36)
                    .background(pal.playGreen, in: Circle())
                    .breathing()
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleButtonStyle())
            .accessibilityLabel(engine.isPlaying ? "暂停" : "播放")
            .keyboardShortcut(.space, modifiers: [])
            iconButton("stop.fill", label: "停止", pal: pal) {
                engine.stopPlayback()
            }
            iconButton("forward.end.fill", label: "下一首", pal: pal) {
                engine.onNext?()
            }
            .keyboardShortcut(.downArrow, modifiers: [])
            if !narrow {
                iconButton("gobackward.5", label: "快退 5 秒", pal: pal) {
                    engine.seekBy(-5)
                }
                .keyboardShortcut(.leftArrow, modifiers: [])
                iconButton("goforward.5", label: "快进 5 秒", pal: pal) {
                    engine.seekBy(5)
                }
                .keyboardShortcut(.rightArrow, modifiers: [])
            }
            if showLoopAB {
            iconButton(engine.loopMode.icon, label: engine.loopMode.label,
                       pal: pal, active: engine.loopMode != .list) {
                engine.loopMode = engine.loopMode.next
            }
            // AB 循环：A/B 设点，红点指示已设
            HStack(spacing: 2) {
                abButton("A", set: engine.abA != nil, pal: pal) {
                    engine.setABPointA()
                }
                abButton("B", set: engine.abB != nil, pal: pal) {
                    engine.setABPointB()
                }
                if engine.abA != nil {
                    iconButton("xmark", label: "清除 AB", pal: pal) {
                        engine.clearAB()
                    }
                }
            }
            }
        }
    }

    /// 循环 + AB（窄屏第二行与宽屏播放键组共用）
    private func loopAB(pal: Palette) -> some View {
        HStack(spacing: 4) {
            iconButton(engine.loopMode.icon, label: engine.loopMode.label,
                       pal: pal, active: engine.loopMode != .list) {
                engine.loopMode = engine.loopMode.next
            }
            abButton("A", set: engine.abA != nil, pal: pal) {
                engine.setABPointA()
            }
            abButton("B", set: engine.abB != nil, pal: pal) {
                engine.setABPointB()
            }
            if engine.abA != nil {
                iconButton("xmark", label: "清除 AB", pal: pal) {
                    engine.clearAB()
                }
            }
        }
        .padding(.horizontal, 4).padding(.vertical, 2)
        .background(pal.panel, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14)
            .stroke(pal.border, lineWidth: 1))
    }

    private func abButton(_ label: String, set: Bool, pal: Palette,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(set ? pal.green : pal.secondary)
                .frame(width: 26, height: 28)
                .background(set ? pal.greenSoft : pal.panelAlt, in: Capsule())
                .overlay(Capsule().stroke(pal.border))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .help("设 AB 循环 \(label) 点（当前位置）")
    }

    private func lcd(pal: Palette, narrow: Bool) -> some View {
        let bbt = engine.barBeatTick
        return HStack(spacing: narrow ? 6 : 14) {
            Circle()
                .fill(engine.isPlaying ? pal.green : pal.faint)
                .frame(width: 7, height: 7)
                .opacity(engine.isPlaying && !reduceMotion
                         ? (pulse ? 0.35 : 1) : 1)
                .animation(engine.isPlaying && !reduceMotion
                           ? .easeInOut(duration: 0.9)
                               .repeatForever(autoreverses: true)
                           : .default, value: pulse)
                .onAppear { pulse = true }
                .accessibilityLabel(engine.isPlaying ? "播放中" : "已暂停")
            if narrow {
                // 窄屏 LCD 只留时间+BPM：小节.tick 长串是整行
                // 溢出主因，完整信息宽屏/音轨页都有。
                lcdField(formatTimeTenths(engine.position),
                         caption: "时间", pal: pal, big: true)
                lcdField(String(format: "%.0f", engine.bpm),
                         caption: "BPM", pal: pal, big: true)
            } else {
                lcdField(String(format: "%d.%d.%d",
                                bbt.bar, bbt.beat, bbt.tick),
                         caption: "小节.拍.tick", pal: pal, big: true)
                lcdField(String(format: "%.2f", engine.bpm),
                         caption: "BPM", pal: pal, big: true)
            }
            if !narrow {
                lcdField(engine.parsed?.timeSignatureText ?? "4/4",
                         caption: "拍号", pal: pal)
                lcdField(engine.parsed?.keySignatureText ?? "C",
                         caption: "调号", pal: pal)
                lcdField(formatTimeTenths(engine.position), caption: "时间",
                         pal: pal)
            }
        }
        .padding(.horizontal, narrow ? 8 : 10)
        .frame(minHeight: 36)
        .background(pal.displayBG)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(pal.borderStrong))
    }

    private func lcdField(_ value: String, caption: String, pal: Palette,
                          big: Bool = false) -> some View {
        VStack(spacing: 0) {
            Text(value)
                .font(.system(size: big ? 17 : 14, weight: .semibold,
                              design: .monospaced))
                .foregroundStyle(pal.displayText)
                .keyText(minScale: 0.7)
            Text(caption)
                .font(.system(size: 9))
                .foregroundStyle(pal.displayDim)
                .keyText(minScale: 0.7)
        }
    }

    private func speedTranspose(pal: Palette) -> some View {
        HStack(spacing: 4) {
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
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(pal.text)
                    .frame(width: 42, height: 28)
                    .background(pal.panelAlt)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(pal.border))
            }
            .help("倍速")
            HStack(spacing: 1) {
                Button { engine.setTranspose(engine.transpose - 1) } label: {
                    Image(systemName: "minus").frame(width: 22, height: 28)
                        .contentShape(Rectangle())
                }
                Text("\(engine.transpose > 0 ? "+" : "")\(engine.transpose)")
                    .font(.system(size: 11, design: .monospaced))
                    .frame(width: 26)
                Button { engine.setTranspose(engine.transpose + 1) } label: {
                    Image(systemName: "plus").frame(width: 22, height: 28)
                        .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(pal.text)
            .background(pal.panelAlt)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(pal.border))
            .help("移调（半音，鼓不移）")
        }
    }

    /// 音色切换：与音色窗一键预设一致——音符盒 / 三套内置库 /
    /// 已导入库整曲换全局，单独指定轨不动，超上限拒绝保持原状态。
    private func soundSwitch(pal: Palette, narrow: Bool) -> some View {
        HStack(spacing: 2) {
            soundButton("音符盒", icon: "cube",
                        active: engine.globalTimbreID()
                            == PlayerEngine.noteBlockTimbreID,
                        pal: pal) {
                engine.applyGlobalTimbre(PlayerEngine.noteBlockTimbreID,
                                        store: soundFonts)
            }
            Menu {
                ForEach(soundFonts.builtinLibraryItems) { item in
                    Button {
                        engine.applyGlobalTimbre(item.id, store: soundFonts)
                    } label: {
                        Label(item.shortName,
                              systemImage: engine.globalTimbreID() == item.id
                                ? "checkmark" : "music.note")
                    }
                }
                if !soundFonts.importedItems.isEmpty {
                    Divider()
                    ForEach(soundFonts.importedItems) { item in
                        Button {
                            engine.applyGlobalTimbre(item.id,
                                                    store: soundFonts)
                        } label: {
                            Label(item.shortName,
                                  systemImage: engine.globalTimbreID()
                                      == item.id
                                    ? "checkmark" : "music.note")
                        }
                    }
                }
                Divider()
                Button { ui.requestImport(.soundFont) } label: {
                    Label("导入 SF2 音色库…",
                          systemImage: "square.and.arrow.down")
                }
                Button { ui.phoneTab = .soundFont } label: {
                    Label("打开音色页", systemImage: "waveform")
                }
            } label: {
                HStack(spacing: 2) {
                    Text("SF2")
                    if !narrow {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .semibold))
                    }
                }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(engine.globalTimbreID()
                                     != PlayerEngine.noteBlockTimbreID
                                     ? pal.green : pal.text)
                    .padding(.horizontal, 7)
                    .frame(height: 26)
                    .background(engine.globalTimbreID()
                                != PlayerEngine.noteBlockTimbreID
                                ? pal.greenSoft : Color.clear,
                                in: Capsule())
            }
            .help("SF2 音色库（整曲换全局）")
        }
        .padding(2)
        .background(pal.panelAlt, in: Capsule())
        .overlay(Capsule().stroke(pal.border, lineWidth: 1))
    }

    private func soundButton(_ label: String, icon: String, active: Bool,
                             pal: Palette,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 10))
                Text(label)
            }
            .font(.system(size: 11, weight: active ? .semibold : .regular))
            .keyText(minScale: 0.8)
                .foregroundStyle(active ? pal.green : pal.text)
                .padding(.horizontal, 7)
                .frame(height: 26)
                .background(active ? pal.greenSoft : Color.clear,
                            in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(PressScaleButtonStyle())
    }

    private func iconButton(_ icon: String, label: String, pal: Palette,
                            active: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(active ? pal.green : pal.text)
                .frame(width: 34, height: 32)
                .background(active ? pal.greenSoft : pal.panelAlt)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(pal.border))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(label)
        .help(label)
    }

    /// 细进度线：3px 灰轨道 + 白（浅色黑）填充 + 小圆钮，
    /// AB 区段灰高亮；拖动只预览、松手 seek（与旧 Slider 同语义）。
    private func seekBar(pal: Palette) -> some View {
        let duration = max(0.1, engine.duration)
        let value = seekDragValue ?? engine.position
        let fraction = min(1, max(0, value / duration))
        return GeometryReader { geo in
            let width = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(pal.panelAlt)
                    .frame(height: 3)
                if let a = engine.abA {
                    let start = min(1, max(0, a / duration))
                    let end = min(1, max(start,
                        (engine.abB ?? duration) / duration))
                    Capsule().fill(pal.loopFill)
                        .frame(width: max(0, width * (end - start)),
                               height: 3)
                        .offset(x: width * start)
                }
                Capsule()
                    .fill(pal.green)
                    .frame(width: width * fraction, height: 3)
                Circle()
                    .fill(pal.green)
                    .frame(width: 9, height: 9)
                    .scaleEffect(seekDragValue != nil && !reduceMotion
                                 ? 1.45 : 1)
                    .animation(reduceMotion ? nil
                               : .spring(response: 0.25,
                                         dampingFraction: 0.7),
                               value: seekDragValue != nil)
                    .offset(x: max(0, width * fraction - 4.5))
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { gesture in
                    guard engine.parsed != nil, width > 0 else { return }
                    let frac = min(1, max(0,
                        gesture.location.x / width))
                    seekDragValue = frac * duration
                }
                .onEnded { _ in
                    if let target = seekDragValue {
                        engine.seek(to: target)
                        seekDragValue = nil
                    }
                })
        }
        .frame(height: 18)
        .opacity(engine.parsed == nil ? 0.45 : 1)
        .accessibilityElement()
        .accessibilityLabel("播放进度")
        .accessibilityValue("\(formatTime(value)) / \(formatTime(engine.duration))")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: engine.seekBy(5)
            case .decrement: engine.seekBy(-5)
            @unknown default: break
            }
        }
    }

    private func seekRow(pal: Palette, narrow: Bool) -> some View {
        HStack(spacing: 6) {
            Text(formatTime(seekDragValue ?? engine.position))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(pal.secondary)
                .frame(width: 42, alignment: .trailing)
            seekBar(pal: pal)
            Text(formatTime(engine.duration))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(pal.secondary)
                .frame(width: 42, alignment: .leading)
            if let a = engine.abA {
                Text("AB \(formatTime(a))–\(engine.abB.map(formatTime) ?? "…")")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(pal.green)
                    .keyText(minScale: 0.8)
                    .fixedSize()
            }
            if !narrow {
                HStack(spacing: 3) {
                    Image(systemName: "speaker.wave.2")
                        .font(.system(size: 11)).foregroundStyle(pal.secondary)
                    Slider(value: Binding(
                        get: { Double(engine.masterVolume) },
                        set: { engine.setMasterVolume(Float($0), commit: false) }),
                           in: 0...1, onEditingChanged: { editing in
                        if !editing {
                            engine.setMasterVolume(engine.masterVolume,
                                                   commit: true)
                        }
                    })
                    .controlSize(.mini)
                    .tint(pal.controlTint)
                    .frame(width: 72)
                }
                .help("主音量")
            }
            if !narrow {
                Text(engine.currentSong?.title ?? "")
                    .font(.system(size: 11)).foregroundStyle(pal.faint)
                    .keyText(minScale: 0.85)
                    .frame(maxWidth: 180, alignment: .leading)
            }
        }
        .padding(.horizontal, Layout.page)
        .frame(minHeight: 22)
    }
}

// MARK: - 迷你走带（悬浮玻璃条，点开完整走带）

/// 迷你走带：封面缩略 + 标题/副题 + 白圆播放键 + 下一首，
/// 底部一条细进度线。学 SoundOne tabViewBottomAccessory
/// 迷你播放器收纳法（参数自定）：常驻只占一层，
/// 循环/AB/音色/seek/LCD 全在点开的完整走带里，功能不丢。
struct MiniTransportView: View {
    @EnvironmentObject private var engine: PlayerEngine
    @EnvironmentObject private var ui: UIState
    @Environment(\.colorScheme) private var scheme
    @State private var expanded = false

    private var pal: Palette { Palette(isDark: scheme == .dark) }

    private var progress: Double {
        guard engine.duration > 0 else { return 0 }
        return min(1, max(0, engine.position / engine.duration))
    }

    var body: some View {
        HStack(spacing: 10) {
            Button { expanded = true } label: {
                HStack(spacing: 10) {
                    coverThumb
                    VStack(alignment: .leading, spacing: 1) {
                        Text(engine.currentSong?.title
                             ?? "未打开曲目")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(pal.text)
                            .keyText(minScale: 0.8)
                        Text(miniSubtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(pal.secondary)
                            .keyText(minScale: 0.8)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("展开完整走带")
            playButton
            Button { engine.onNext?() } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(pal.text)
                    .frame(width: 36, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleButtonStyle())
            .accessibilityLabel("下一首")
        }
        .padding(.leading, 8).padding(.trailing, 6)
        .frame(height: 60)
        .nativeGlassCapsule(dark: pal.isDark)
        .overlay(alignment: .bottom) { progressLine }
        .sheet(isPresented: $expanded) { fullTransport }
    }

    private var miniSubtitle: String {
        guard let song = engine.currentSong else {
            return "点曲库选一首，或导入 MIDI"
        }
        var parts: [String] = []
        parts.append(formatTime(engine.position))
        parts.append(formatTime(song.duration))
        parts.append(String(format: "%.0f BPM", engine.bpm))
        return parts.joined(separator: " / ")
    }

    @ViewBuilder
    private var coverThumb: some View {
        if let song = engine.currentSong {
            SongCoverView(songID: song.id, pal: pal,
                          cornerRadius: 12)
                .frame(width: 44, height: 44)
        } else {
            RoundedRectangle(cornerRadius: 12,
                             style: .continuous)
                .fill(Color.white.opacity(pal.isDark ? 0.14 : 0.4))
                .overlay(
                    Image(systemName: "music.note")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(pal.secondary))
                .frame(width: 44, height: 44)
        }
    }

    private var playButton: some View {
        Button { engine.togglePlay() } label: {
            Group {
                if engine.isPreparing {
                    ProgressView().controlSize(.small)
                        .tint(.black)
                } else {
                    Image(systemName: engine.isPlaying
                          ? "pause.fill" : "play.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.black)
                        .contentTransition(
                            .symbolEffect(.replace))
                }
            }
            .frame(width: 44, height: 44)
            .background(.white, in: Circle())
            .shadow(color: .black.opacity(0.28), radius: 8, y: 3)
            .contentShape(Circle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(engine.isPlaying ? "暂停" : "播放")
    }

    private var progressLine: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.22))
                Capsule().fill(Color.white.opacity(0.88))
                    .frame(width: geo.size.width * progress)
            }
        }
        .frame(height: 3)
        .padding(.horizontal, 22)
        .offset(y: 1.5)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var fullTransport: some View {
        VStack(spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(engine.currentSong?.title ?? "未打开曲目")
                        .font(.system(size: 20, weight: .heavy))
                        .foregroundStyle(pal.text)
                        .keyText(minScale: 0.8)
                    Text("完整走带 · 循环 / AB / 音色 / 进度")
                        .font(.system(size: 12))
                        .foregroundStyle(pal.secondary)
                }
                Spacer(minLength: 0)
                Button { expanded = false } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(pal.text)
                        .frame(width: 36, height: 36)
                        .nativeGlassCapsule(dark: pal.isDark)
                        .contentShape(Circle())
                }
                .buttonStyle(PressScaleButtonStyle())
                .accessibilityLabel("关闭完整走带")
            }
            .padding(.horizontal, NativeLayout.margin)
            TransportView()
                .frame(height: 190)
            Spacer(minLength: 0)
        }
        .padding(.top, 18)
        .background { AuroraBackgroundView().ignoresSafeArea() }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
