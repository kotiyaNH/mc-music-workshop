import SwiftUI

// MARK: - UI2 MIDI 编辑器（全重写路4）
// 新 UI 挂现有编辑逻辑层（MidiEditorState / 草稿存储 /
// SMF 写出）：dirty 指示、草稿自动保存与恢复、导出真回执
// （父级落盘返回 true 才清 dirty/草稿，失败保留并明说）。
// 卷帘点选、检查器步进、加/删/复制、撤销/重做、通道过滤、
// 缩放翻页全部真实接线，无摆设按钮。
// 父级须 .id(songID) 防换歌串曲（同旧编辑器口径）。

/// 编辑器引擎接口协议占位（新逻辑层实现后替换适配器）。
protocol UI2EditorEngine: AnyObject {
    func makeState(parsed: ParsedMIDI, title: String) -> MidiEditorState
    func loadDraft(songID: String) -> MidiEditorDraft?
    func saveDraft(_ draft: MidiEditorDraft)
    func clearDraft(songID: String)
}

final class UI2EditorEngineAdapter: UI2EditorEngine {
    static let shared = UI2EditorEngineAdapter()
    func makeState(parsed: ParsedMIDI,
                   title: String) -> MidiEditorState {
        MidiEditorState.fromParsed(parsed, title: title)
    }
    func loadDraft(songID: String) -> MidiEditorDraft? {
        MidiEditorDraftStore.load(songID: songID)
    }
    func saveDraft(_ draft: MidiEditorDraft) {
        MidiEditorDraftStore.save(draft)
    }
    func clearDraft(songID: String) {
        MidiEditorDraftStore.clear(songID: songID)
    }
}

struct UI2EditorView: View {
    @StateObject private var state: MidiEditorState
    let title: String
    let songID: String
    /// 父级落盘：返回 true 才算导出成功（真回执）
    let onExport: (Data, String) -> Bool
    var onClose: (() -> Void)? = nil
    var onRegisterActions: ((String, MidiEditorActions?) -> Void)? = nil

    @State private var channelFilter: Int?
    @State private var visibleBars = 4
    @State private var viewStartTick = 0
    @State private var cursorTick = 0
    @State private var cursorPitch = 60
    @State private var receipt: String?
    @State private var receiptOK = false
    @State private var showCloseConfirm = false
    @State private var draftRestoredAt: Date?
    @State private var draftWork: DispatchWorkItem?

    init(parsed: ParsedMIDI, title: String, songID: String = "",
         onExport: @escaping (Data, String) -> Bool,
         onClose: (() -> Void)? = nil,
         onRegisterActions:
            ((String, MidiEditorActions?) -> Void)? = nil) {
        let engine = UI2EditorEngineAdapter.shared
        let session = engine.makeState(parsed: parsed, title: title)
        var restoredAt: Date?
        if let draft = engine.loadDraft(songID: songID),
           draft.division == session.document.division,
           draft.notes != session.notes {
            session.applyDraft(draft.notes)
            restoredAt = draft.savedAt
        }
        _state = StateObject(wrappedValue: session)
        _draftRestoredAt = State(initialValue: restoredAt)
        self.title = title
        self.songID = songID
        self.onExport = onExport
        self.onClose = onClose
        self.onRegisterActions = onRegisterActions
    }

    private var document: MidiEditorDocument { state.document }
    private var windowTicks: Int {
        max(document.ticksPerBar, visibleBars * document.ticksPerBar)
    }
    private var windowNotes: [EditableNote] {
        state.notesInChannel(channelFilter).filter {
            $0.endTick > viewStartTick
                && $0.startTick < viewStartTick + windowTicks
        }
    }
    private var pitchRange: ClosedRange<Int> {
        let pitches = state.notes.map(\.pitch) + [cursorPitch, 60]
        let low = max(0, (pitches.min() ?? 48) - 4)
        let high = min(127, (pitches.max() ?? 72) + 4)
        return low...max(low + 11, high)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            toolbar
            roll
            inspector
            noteList
        }
        .background(DesignTokens.canvas)
        .preferredColorScheme(.dark)
        .onAppear {
            onRegisterActions?(songID, MidiEditorActions(
                isDirty: { state.isDirty },
                export: { performExport() },
                discard: { discardAll() }))
        }
        .onDisappear {
            onRegisterActions?(songID, nil)
            saveDraftNow()
        }
        .onChange(of: state.notes) { _, _ in scheduleDraftSave() }
        .confirmationDialog("有未导出的改动",
                            isPresented: $showCloseConfirm,
                            titleVisibility: .visible) {
            Button("导出后关闭") {
                if performExport() { onClose?() }
            }
            Button("放弃改动关闭", role: .destructive) {
                discardAll()
                onClose?()
            }
            Button("继续编辑", role: .cancel) {}
        } message: {
            Text("改动已自动存为草稿；放弃会清草稿并还原原曲。")
        }
    }

    // MARK: 头部（dirty / 草稿 / 回执）

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(DesignTokens.titleFont(21))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(headerSubtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.6))
                }
                Spacer()
                if state.isDirty {
                    Label("未导出", systemImage: "circle.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Color(hex: 0xFCD34D))
                }
                WhiteCircleButton(
                    systemImage: "square.and.arrow.up", size: 44) {
                    _ = performExport()
                }
                .accessibilityLabel("导出新 MIDI")
                if onClose != nil {
                    Button {
                        if state.isDirty {
                            showCloseConfirm = true
                        } else {
                            onClose?()
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(Color.white.opacity(0.12),
                                        in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭编辑器")
                }
            }
            if let draftRestoredAt {
                Label(draftRestoredText(draftRestoredAt),
                      systemImage: "doc.badge.clock")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color(hex: 0x93C5FD))
            }
            if let receipt {
                Label(receipt,
                      systemImage: receiptOK
                          ? "checkmark.circle.fill"
                          : "exclamationmark.triangle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(receiptOK
                                     ? Color(hex: 0x7EE2A8)
                                     : Color(hex: 0xFF9D94))
            }
            Text("导出为全新 MIDI（仅音符层）：原曲 CC、弯音、"
                 + "歌词不保留。")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.5))
        }
        .padding(.horizontal, DesignTokens.margin)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }

    private func draftRestoredText(_ date: Date) -> String {
        let stamp = date.formatted(
            .dateTime.month().day().hour().minute()
                .locale(Locale(identifier: "zh_CN")))
        return "已恢复草稿（\(stamp)），导出或放弃后清除"
    }

    private var headerSubtitle: String {
        "\(state.notes.count) 个音符 · \(document.beatsPerBar)/"
            + "\(document.beatUnit) 拍 · 网格十六分"
    }

    // MARK: 工具栏

    private var toolbar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                toolButton("撤销", icon: "arrow.uturn.backward",
                           enabled: state.canUndo) {
                    _ = state.undo()
                }
                toolButton("重做", icon: "arrow.uturn.forward",
                           enabled: state.canRedo) {
                    _ = state.redo()
                }
                toolButton("加音符", icon: "plus") {
                    _ = state.addNote(
                        startTick: aligned(cursorTick),
                        pitch: cursorPitch,
                        channel: channelFilter ?? 0)
                }
                toolButton("复制", icon: "plus.square.on.square",
                           enabled: state.selectedNote != nil) {
                    _ = state.duplicateSelected()
                }
                toolButton("删除", icon: "trash",
                           enabled: state.selectedNote != nil,
                           destructive: true) {
                    _ = state.deleteSelected()
                }
                toolButton("升八度", icon: "arrow.up",
                           enabled: state.selectedNote != nil) {
                    _ = state.transposeSelected(12)
                }
                toolButton("降八度", icon: "arrow.down",
                           enabled: state.selectedNote != nil) {
                    _ = state.transposeSelected(-12)
                }
                Menu {
                    Button {
                        channelFilter = nil
                    } label: {
                        if channelFilter == nil {
                            Label("全部通道", systemImage: "checkmark")
                        } else {
                            Text("全部通道")
                        }
                    }
                    ForEach(state.channels, id: \.self) { channel in
                        Button {
                            channelFilter = channel
                        } label: {
                            if channelFilter == channel {
                                Label("通道 \(channel + 1)",
                                      systemImage: "checkmark")
                            } else {
                                Text("通道 \(channel + 1)")
                            }
                        }
                    }
                } label: {
                    Label(channelFilter.map { "通道 \($0 + 1)" }
                          ?? "全部通道",
                          systemImage: "line.3.horizontal.decrease")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(Color.white.opacity(0.12),
                                    in: Capsule())
                }
                toolButton("上一页", icon: "chevron.left",
                           enabled: viewStartTick > 0) {
                    viewStartTick = max(0, viewStartTick - windowTicks)
                }
                toolButton("下一页", icon: "chevron.right") {
                    viewStartTick += windowTicks
                }
                toolButton("放大", icon: "plus.magnifyingglass",
                           enabled: visibleBars > 1) {
                    visibleBars = max(1, visibleBars / 2)
                }
                toolButton("缩小", icon: "minus.magnifyingglass",
                           enabled: visibleBars < 32) {
                    visibleBars = min(32, visibleBars * 2)
                }
            }
            .padding(.horizontal, DesignTokens.margin)
            .padding(.vertical, 8)
        }
    }

    private func toolButton(_ title: String, icon: String,
                            enabled: Bool = true,
                            destructive: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(destructive
                                 ? Color(hex: 0xFF9D94) : .white)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color.white.opacity(0.12), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
    }

    // MARK: 卷帘（点选 / 点空白设加音光标）

    private var roll: some View {
        GeometryReader { geo in
            let range = pitchRange
            let rows = max(1, range.count)
            let rowH = geo.size.height / CGFloat(rows)
            Canvas { context, size in
                // 小节线
                let barW = size.width
                    * CGFloat(document.ticksPerBar)
                    / CGFloat(windowTicks)
                var x: CGFloat = 0
                while x <= size.width {
                    var path = Path()
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                    context.stroke(path,
                                   with: .color(.white.opacity(0.14)),
                                   lineWidth: 1)
                    x += barW
                }
                // 黑键行底
                for pitch in range where MidiPitchNames.isBlackKey(pitch) {
                    let y = CGFloat(range.upperBound - pitch) * rowH
                    context.fill(
                        Path(CGRect(x: 0, y: y,
                                    width: size.width, height: rowH)),
                        with: .color(.white.opacity(0.045)))
                }
                // 音符
                for note in windowNotes {
                    let rect = noteRect(note, size: size,
                                        range: range, rowH: rowH)
                    let selected = note.id == state.selectedID
                    context.fill(
                        Path(roundedRect: rect, cornerRadius: 3),
                        with: .color(selected
                                     ? .white
                                     : channelColor(note.channel)
                                        .opacity(0.85)))
                }
                // 加音光标
                if cursorTick >= viewStartTick,
                   cursorTick < viewStartTick + windowTicks,
                   range.contains(cursorPitch) {
                    let cx = CGFloat(cursorTick - viewStartTick)
                        / CGFloat(windowTicks) * size.width
                    let cy = CGFloat(range.upperBound - cursorPitch)
                        * rowH
                    context.stroke(
                        Path(CGRect(x: cx, y: cy,
                                    width: max(10, barW / 4),
                                    height: rowH)),
                        with: .color(Color(hex: 0xFCD34D)),
                        lineWidth: 1.5)
                }
            }
            .background(Color.white.opacity(0.04))
            .clipShape(RoundedRectangle(cornerRadius: 18,
                                        style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18,
                                      style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 0.5))
            .contentShape(Rectangle())
            .onTapGesture { location in
                handleRollTap(location, size: geo.size,
                              range: range, rowH: rowH)
            }
        }
        .frame(height: 300)
        .padding(.horizontal, DesignTokens.margin)
    }

    private func noteRect(_ note: EditableNote, size: CGSize,
                          range: ClosedRange<Int>,
                          rowH: CGFloat) -> CGRect {
        let x = CGFloat(note.startTick - viewStartTick)
            / CGFloat(windowTicks) * size.width
        let w = max(4, CGFloat(note.durationTicks)
            / CGFloat(windowTicks) * size.width)
        let y = CGFloat(range.upperBound - note.pitch) * rowH
        return CGRect(x: x, y: y + 1, width: w,
                      height: max(3, rowH - 2))
    }

    private func handleRollTap(_ location: CGPoint, size: CGSize,
                               range: ClosedRange<Int>,
                               rowH: CGFloat) {
        guard size.width > 0, rowH > 0 else { return }
        let tick = viewStartTick + Int(
            location.x / size.width * CGFloat(windowTicks))
        let row = Int(location.y / rowH)
        let pitch = min(127, max(0, range.upperBound - row))
        if let hit = state.noteAt(tick: tick, pitch: pitch,
                                  channel: channelFilter) {
            state.select(hit.id)
            cursorTick = hit.startTick
            cursorPitch = hit.pitch
        } else {
            state.select(nil)
            cursorTick = aligned(tick)
            cursorPitch = pitch
        }
    }

    private func aligned(_ tick: Int) -> Int {
        let grid = max(1, document.gridTicks)
        return max(0, tick / grid * grid)
    }

    private func channelColor(_ channel: Int) -> Color {
        let palette: [UInt32] = [
            0x2DD4BF, 0xF472B6, 0xFBBF24, 0x60A5FA,
            0xA78BFA, 0x34D399, 0xFB923C, 0x38BDF8,
        ]
        return Color(hex: palette[abs(channel) % palette.count])
    }

    // MARK: 检查器

    private var inspector: some View {
        Group {
            if let note = state.selectedNote {
                VStack(alignment: .leading, spacing: 10) {
                    Text("选中 \(MidiPitchNames.name(note.pitch))"
                         + " · 通道 \(note.channel + 1)"
                         + " · 第 \(note.startTick / document.ticksPerBar + 1) 小节")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                    HStack(spacing: 16) {
                        stepper("音高", value: note.pitch) {
                            _ = state.setSelectedPitch($0)
                        }
                        stepper("力度", value: note.velocity) {
                            _ = state.setSelectedVelocity($0)
                        }
                    }
                    HStack(spacing: 8) {
                        toolButton("左移一格", icon: "arrow.left") {
                            _ = state.moveSelected(
                                deltaTicks: -document.gridTicks)
                        }
                        toolButton("右移一格", icon: "arrow.right") {
                            _ = state.moveSelected(
                                deltaTicks: document.gridTicks)
                        }
                        toolButton("时值减半", icon: "divide") {
                            _ = state.scaleSelectedDuration(
                                numerator: 1, denominator: 2)
                        }
                        toolButton("时值加倍", icon: "multiply") {
                            _ = state.scaleSelectedDuration(
                                numerator: 2, denominator: 1)
                        }
                    }
                }
            } else {
                Text("点卷帘音符选中编辑；点空白设加音光标"
                     + "（\(MidiPitchNames.name(cursorPitch))），"
                     + "再点「加音符」。")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.65))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: 20,
                                         style: .continuous))
        .padding(.horizontal, DesignTokens.margin)
        .padding(.top, 12)
    }

    private func stepper(_ label: String, value: Int,
                         set: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.75))
            Button {
                set(value - 1)
            } label: {
                Image(systemName: "minus")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(Color.white.opacity(0.12), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(label)减小")
            Text("\(value)")
                .font(.system(size: 15, weight: .bold,
                              design: .monospaced))
                .foregroundStyle(.white)
                .frame(minWidth: 36)
            Button {
                set(value + 1)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(Color.white.opacity(0.12), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(label)增大")
        }
    }

    // MARK: 音符列表（当前窗口）

    private var noteList: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(spacing: 6) {
                if windowNotes.isEmpty {
                    Text("当前窗口没有音符，翻页或点「加音符」。")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.6))
                        .padding(.vertical, 18)
                }
                ForEach(windowNotes.prefix(200)) { note in
                    Button {
                        state.select(note.id)
                        cursorTick = note.startTick
                        cursorPitch = note.pitch
                    } label: {
                        HStack(spacing: 10) {
                            Circle()
                                .fill(channelColor(note.channel))
                                .frame(width: 9, height: 9)
                            Text(MidiPitchNames.name(note.pitch))
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 52, alignment: .leading)
                            Text("通道 \(note.channel + 1) · 力度 "
                                 + "\(note.velocity) · 时值 "
                                 + "\(note.durationTicks) tick")
                                .font(.system(size: 12))
                                .foregroundStyle(.white.opacity(0.6))
                            Spacer()
                            if note.id == state.selectedID {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(.white)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Color.white.opacity(
                            note.id == state.selectedID ? 0.16 : 0.05),
                            in: RoundedRectangle(cornerRadius: 14,
                                                 style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                if windowNotes.count > 200 {
                    Text("仅列前 200 个，缩小窗口或按通道过滤查看其余。")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            .padding(.horizontal, DesignTokens.margin)
            .padding(.vertical, 12)
            .padding(.bottom, DesignTokens.dockClearance)
        }
    }

    // MARK: 导出真回执 / 草稿

    @discardableResult
    private func performExport() -> Bool {
        let name = MidiExportFileName.suggestedName(title: title)
        let ok = onExport(state.exportData(), name)
        receiptOK = ok
        if ok {
            state.markExported()
            UI2EditorEngineAdapter.shared.clearDraft(songID: songID)
            draftRestoredAt = nil
            receipt = "已导出 \(name)，已入库"
        } else {
            receipt = "导出失败：文件没落盘，改动与草稿已保留"
        }
        return ok
    }

    private func discardAll() {
        state.discardEdits()
        UI2EditorEngineAdapter.shared.clearDraft(songID: songID)
        draftRestoredAt = nil
        receipt = nil
    }

    private func scheduleDraftSave() {
        draftWork?.cancel()
        let work = DispatchWorkItem { saveDraftNow() }
        draftWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8,
                                      execute: work)
    }

    private func saveDraftNow() {
        guard !songID.isEmpty else { return }
        if state.isDirty {
            UI2EditorEngineAdapter.shared.saveDraft(MidiEditorDraft(
                songID: songID, title: title, savedAt: Date(),
                division: document.division, notes: state.notes))
        } else {
            UI2EditorEngineAdapter.shared.clearDraft(songID: songID)
        }
    }
}
