import SwiftUI
// 模块化拆分：自 Panels.swift 纯搬移，入口与逻辑不变。

// MARK: - 音色

struct SoundFontView: View {
    @EnvironmentObject private var engine: PlayerEngine
    @EnvironmentObject private var soundFonts: SoundFontStore
    @EnvironmentObject private var ui: UIState
    @Environment(\.colorScheme) private var scheme
    /// 待确认删除（自定义库删了不可恢复，必须先确认）
    @State private var pendingDelete: (item: SoundFontItem,
                                       downloaded: Bool,
                                       wasSelected: Bool)?

    private var pal: Palette { Palette(isDark: scheme == .dark) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ModuleCard(number: "01", title: "音色模式", pal: pal,
                           entranceIndex: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    CapsuleTabs(
                        options: SoundMode.allCases.map { ($0, $0.label) },
                        selection: Binding(
                            get: { engine.soundMode },
                            set: { mode in
                                // 选中库未下载时点真实乐器只触发
                                // 下载、不切模式，胶囊自动弹回
                                if mode == .real,
                                   soundFonts.needsDownload(
                                       id: soundFonts.selectedID) {
                                    soundFonts.download(soundFonts.selected)
                                    return
                                }
                                // 与一键预设同一入口：超上限/加载失败
                                // 保持原模式，胶囊自动弹回
                                engine.applyGlobalTimbre(
                                    mode == .noteBlock
                                        ? PlayerEngine.noteBlockTimbreID
                                        : soundFonts.selectedID,
                                    store: soundFonts)
                            }),
                        pal: pal)
                    Text(engine.soundMode == .noteBlock
                         ? "自研合成音符块音色（无游戏采样），按 GM 乐器分组映射 harp/bell/guitar/bass/flute 等，鼓组分 bd/snare/hat。"
                         : "真实乐器：用 SF2 音色库演奏全部 128 种 GM 乐器与鼓组。")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                }
                ModuleCard(number: "02", title: "SF2 音色库", pal: pal,
                           entranceIndex: 1) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        Text("TimGM6mb 随包附带，开箱可用；GeneralUser GS / FluidR3 Mono 按需下载，下载后离线可用，可删除释放空间。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Button {
                            ui.requestImport(.soundFont)
                        } label: {
                            Label("导入 sf2", systemImage: "plus")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(pal.onAccent)
                                .padding(.horizontal, 12).frame(height: 30)
                                .background(pal.playGreen, in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(PressScaleButtonStyle())
                        .fixedSize()
                    }
                    ForEach(soundFonts.items) { item in
                        soundFontRow(item)
                    }
                    Text("支持 .sf2；SF3（Ogg 压缩采样）与 DLS 不支持，导入时会明确报错。下载支持断点续传并校验 SHA-256；切换音色库保留播放位置，加载失败自动保持原音色。")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                }
                presetSection
                channelTimbreSection
            }
            .padding(Layout.page)
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(.snappy(duration: 0.3),
                       value: soundFonts.items.map(\.id))
            .animation(.easeInOut(duration: 0.2),
                       value: soundFonts.selectedID)
        }
        .scrollDismissesKeyboard(.interactively)
        .confirmationDialog(
            "删除音色库「\(pendingDelete?.item.shortName ?? "")」？",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                guard let pending = pendingDelete else { return }
                pendingDelete = nil
                if pending.downloaded {
                    soundFonts.deleteDownloaded(pending.item)
                } else {
                    soundFonts.delete(pending.item)
                }
                engine.handleSoundFontDeleted(
                    pending.item.id,
                    wasGlobalSelected: pending.wasSelected)
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: {
            Text(pendingDelete?.downloaded == true
                 ? "将删除已下载文件释放空间，之后可重新下载。"
                 : "自定义音色库删除后不可恢复。")
        }
    }

    // MARK: - 02 音色库行（随包 / 按需下载 / 自定义）

    private func soundFontRow(_ item: SoundFontItem) -> some View {
        let state = soundFonts.downloadStates[item.id]
        let needsDownload = item.isDownloadable && !item.isDownloaded
        let isSelected = soundFonts.selectedID == item.id
        return HStack(spacing: 10) {
            Image(systemName: isSelected
                    ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(isSelected ? pal.green : .secondary)
                .contentTransition(.symbolEffect(.replace))
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.system(size: 14))
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                Text(soundFontSubtitle(item, state: state))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                if isSelected, needsDownload {
                    Text("已选为全局，下载前播放回退 TimGM6mb")
                        .font(.system(size: 11))
                        .foregroundStyle(pal.accent)
                }
                if let message = state?.errorMessage {
                    Text(message)
                        .font(.system(size: 11))
                        .foregroundStyle(pal.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            if needsDownload {
                if state?.isDownloading == true {
                    VStack(alignment: .trailing, spacing: 4) {
                        HStack(spacing: 6) {
                            ProgressView(value: state?.progress ?? 0)
                                .frame(width: 64)
                                .tint(pal.green)
                            Text("\(Int((state?.progress ?? 0) * 100))%")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(pal.secondary)
                                .fixedSize()
                        }
                        Text((state?.progress ?? 0) >= 1
                             ? "校验中…" : "下载中")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                    Button("取消") {
                        soundFonts.cancelDownload(item)
                    }
                    .buttonStyle(ChipButtonStyle(pal: pal))
                    .fixedSize()
                } else {
                    Button(downloadButtonTitle(item: item, state: state)) {
                        soundFonts.download(item)
                    }
                    .buttonStyle(ChipButtonStyle(pal: pal))
                    .fixedSize()
                    if (state?.progress ?? 0) > 0 {
                        // 清除暂停的下载进度与续传数据
                        Button(role: .destructive) {
                            pendingDelete = (item, true, isSelected)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(ChipButtonStyle(pal: pal, danger: true))
                        .fixedSize()
                        .accessibilityLabel("清除下载进度")
                    }
                }
            } else {
                if !isSelected || engine.soundMode != .real {
                    Button("选用") {
                        engine.applyGlobalTimbre(item.id, store: soundFonts)
                    }
                    .buttonStyle(ChipButtonStyle(pal: pal))
                    .fixedSize()
                }
                if item.isDownloaded {
                    Button(role: .destructive) {
                        pendingDelete = (item, true, isSelected)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(ChipButtonStyle(pal: pal, danger: true))
                    .fixedSize()
                    .accessibilityLabel("删除下载的音色库")
                } else if !item.isBuiltin {
                    Button(role: .destructive) {
                        pendingDelete = (item, false, isSelected)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(ChipButtonStyle(pal: pal, danger: true))
                    .fixedSize()
                    .accessibilityLabel("删除音色库")
                }
            }
        }
        .padding(10)
        .background(isSelected ? pal.greenSoft : pal.panelAlt,
                    in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14)
            .stroke(pal.border, lineWidth: 1))
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    private func soundFontSubtitle(
        _ item: SoundFontItem, state: SoundFontDownloadState?
    ) -> String {
        if item.bundleResource != nil {
            return "内置 · 随包附带"
        }
        if item.isDownloadable {
            if item.isDownloaded {
                return "已下载 · \(item.sizeText)"
            }
            if state?.isDownloading == true {
                return "按需下载 · \(item.sizeText)"
            }
            if (state?.progress ?? 0) > 0 {
                return "已暂停 \(Int((state?.progress ?? 0) * 100))%"
                    + " · \(item.sizeText)"
            }
            if soundFonts.hasResumeData(for: item) {
                return "已暂停 · \(item.sizeText)"
            }
            return "未下载 · \(item.sizeText)"
        }
        return "自定义 · \(item.sizeText)"
    }

    private func downloadButtonTitle(
        item: SoundFontItem, state: SoundFontDownloadState?
    ) -> String {
        if state?.errorMessage != nil { return "重试" }
        if (state?.progress ?? 0) > 0
            || soundFonts.hasResumeData(for: item) {
            return "继续下载"
        }
        return "下载"
    }

    // MARK: - 03 一键预设（整曲换全局，单独指定轨不动）

    private var presetSection: some View {
        ModuleCard(number: "03", title: "一键预设", pal: pal,
                   entranceIndex: 2) {
        VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104),
                                         spacing: 8)],
                      alignment: .leading, spacing: 8) {
                presetCapsule(id: PlayerEngine.noteBlockTimbreID,
                              label: "音符盒")
                ForEach(soundFonts.builtinLibraryItems) { item in
                    presetCapsule(
                        id: item.id,
                        label: item.isDownloadable && !item.isDownloaded
                            ? "\(item.shortName) ↓" : item.shortName)
                }
                ForEach(soundFonts.importedItems) { item in
                    presetCapsule(id: item.id, label: item.shortName)
                }
            }
            Text("整曲换全局音色，单独指定过的轨保持不变。"
                 + "同时最多加载 \(PlayerEngine.maxSoundFontCount) 套音色库"
                 + (engine.parsed != nil
                    ? "，当前曲目已加载 \(engine.loadedSoundFontCount())/"
                        + "\(PlayerEngine.maxSoundFontCount) 套。"
                    : "。"))
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
        }
    }

    private func presetCapsule(id: String, label: String) -> some View {
        let selected = engine.globalTimbreID() == id
        return Button {
            // 未下载库的预设胶囊只触发下载、不切换全局
            if let item = soundFonts.item(forID: id),
               item.isDownloadable, !item.isDownloaded {
                soundFonts.download(item)
            } else {
                engine.applyGlobalTimbre(id, store: soundFonts)
            }
        } label: {
            Text(label)
                .font(.system(size: 12,
                              weight: selected ? .semibold : .regular))
                // 选中白底黑字（浅色靠边框与玻璃底区分）
                .foregroundStyle(selected ? Color.black : pal.text)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 30)
                .padding(.horizontal, 8)
                .background(selected ? Color.white : pal.glassFill,
                            in: Capsule())
                .overlay(Capsule().stroke(
                    selected ? pal.borderStrong : pal.border, lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: - 04 每轨音色

    private var channelTimbreSection: some View {
        ModuleCard(number: "04", title: "每轨音色", pal: pal,
                   entranceIndex: 3,
                   trailing: {
                       if !engine.channelTimbres.isEmpty {
                           Button("全部跟随全局") {
                               engine.clearChannelTimbres()
                           }
                           .font(.system(size: 11))
                           .foregroundStyle(pal.secondary)
                           .buttonStyle(.plain)
                       }
                   }) {
        VStack(alignment: .leading, spacing: 6) {
            if let parsed = engine.parsed {
                Text("给单轨单独指定音色，其余轨跟随全局；"
                     + "同时最多加载 \(PlayerEngine.maxSoundFontCount) 套音色库，"
                     + "切歌自动清空指定。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                ForEach(parsed.channels) { info in
                    channelTimbreRow(info)
                }
            } else {
                Text("还没有打开曲目：先在曲库播放一首，"
                     + "再回来给每轨单独指定音色。")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
        }
    }

    private func channelTimbreRow(_ info: MIDIChannelInfo) -> some View {
        let assigned = engine.channelTimbres[info.channel]
        let effective = engine.effectiveTimbre(for: info.channel)
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("通道 \(info.channel + 1)")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(pal.text)
                Text(info.instrumentName)
                    .font(.system(size: 11))
                    .foregroundStyle(pal.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(minWidth: 76, alignment: .leading)
            TimbreTag(
                text: assigned == nil
                    ? "跟随 · \(soundFonts.timbreLabel(forID: effective))"
                    : soundFonts.timbreLabel(forID: effective),
                pal: pal, assigned: assigned != nil)
            Spacer(minLength: 2)
            Menu {
                Button {
                    engine.setChannelTimbre(info.channel, nil)
                } label: {
                    Label("跟随全局",
                          systemImage: assigned == nil
                              ? "checkmark" : "arrow.triangle.branch")
                }
                Button {
                    engine.setChannelTimbre(
                        info.channel, PlayerEngine.noteBlockTimbreID)
                } label: {
                    Label("音符盒",
                          systemImage: assigned
                              == PlayerEngine.noteBlockTimbreID
                              ? "checkmark" : "cube")
                }
                Divider()
                ForEach(soundFonts.builtinLibraryItems) { item in
                    channelTimbreMenuItem(info.channel, item: item,
                                          assigned: assigned)
                }
                if !soundFonts.importedItems.isEmpty {
                    Divider()
                    ForEach(soundFonts.importedItems) { item in
                        channelTimbreMenuItem(info.channel, item: item,
                                              assigned: assigned)
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Text(assigned == nil
                         ? "跟随全局"
                         : soundFonts.timbreLabel(forID: assigned ?? ""))
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                }
                .foregroundStyle(pal.text)
                .padding(.horizontal, 8)
                .frame(minHeight: 26)
                .background(pal.glassFill, in: Capsule())
                .overlay(Capsule().stroke(pal.border, lineWidth: 1))
                .contentShape(Capsule())
            }
            .accessibilityLabel(
                "通道 \(info.channel + 1) 音色，当前"
                + soundFonts.timbreLabel(forID: effective))
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(assigned != nil ? pal.greenSoft : pal.panelAlt,
                    in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12)
            .stroke(pal.border, lineWidth: 1))
    }

    private func channelTimbreMenuItem(_ channel: Int,
                                       item: SoundFontItem,
                                       assigned: String?) -> some View {
        let needsDownload = item.isDownloadable && !item.isDownloaded
        return Button {
            // 未下载库只触发下载、不指定到该轨
            if needsDownload {
                soundFonts.download(item)
            } else {
                engine.setChannelTimbre(channel, item.id)
            }
        } label: {
            Label(needsDownload
                      ? "\(item.shortName)（未下载，点按下载）"
                      : item.shortName,
                  systemImage: assigned == item.id
                      ? "checkmark"
                      : (needsDownload
                         ? "arrow.down.circle" : "music.note"))
        }
    }
}
