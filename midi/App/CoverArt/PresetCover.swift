import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// 预制封面 + 自定义封面选择层（27.8.3）。
///
/// 优先级（全 App 唯一口径）：自定义图 > 预制图 >
/// 模板覆盖 > 程序化自动。CoverArtView 与锁屏封面
/// （nowPlayingArtwork）都按此序解析；歌单/专辑由
/// B 线在代表封面处用 CoverTargetImageView / 下方 API
/// 接入同一套选择。
///
/// 持久化：预制选择存 UserDefaults（键
/// `coverPresetV1|<target.storageKey>`），自定义图存
/// Covers 目录 `<... >_custom.jpg`（单曲沿用旧
/// `<fingerprint>_custom.jpg` 不迁移）；重启不丢，
/// clearCache 不清自定义图（后缀口径已覆盖歌单/专辑）。
///
/// 同步边界：LibrarySync 同步包现只有收藏/歌单/音色/
/// 播放记忆/别名，不带封面（LibrarySyncPackage 无封面
/// 字段）。本文件预留 CoverSelectionRecord 导出/导入
/// API 供同步包加可选字段时接入：只同步预制 id
/// （可移植、几十字节），自定义图不进同步包——包上限
/// 2MB，一张 1024 JPEG base64 即可能撑爆；跨端自定义
/// 图需另走文件通道，不在此冒充已同步。

// MARK: - 目标（单曲 / 歌单 / 专辑统一键空间）

enum CoverTarget: Equatable, Hashable {
    /// 单曲：内容指纹（MidiCoverSignature.fingerprint）
    case track(fingerprint: String)
    /// 歌单：UI2PlaylistStore 的歌单 id
    case playlist(id: String)
    /// 专辑：专辑聚合 key（B 线现有专辑标识原样传入）
    case album(key: String)

    /// 命名空间键，防歌单 id 与专辑 key / 指纹撞键
    var storageKey: String {
        switch self {
        case .track(let fingerprint):
            return "track:\(fingerprint)"
        case .playlist(let id):
            return "playlist:\(id)"
        case .album(let key):
            return "album:\(key)"
        }
    }
}

/// 当前生效的封面来源（优先级解析结果）
enum CoverSelection: Equatable {
    case custom
    case preset(PresetCover)
    case template(CoverTemplate)
    case automatic
}

extension Notification.Name {
    /// 任一目标封面选择变化（预制/自定义/恢复默认）后
    /// 发出，userInfo["storageKey"] 为 CoverTarget 键；
    /// 已显示的封面视图据此刷新，不等父视图重建。
    static let coverSelectionDidChange =
        Notification.Name("coverSelectionDidChange")
}

// MARK: - 预制封面目录

/// 一张成套预制封面：512×512 莫奈色极简单主体图
/// （scripts/make_preset_covers.py 程序化生成，
/// Assets.xcassets 内 CoverPreset* imageset）+
/// 配套 CoverPalette（环境光/融底与图同色系）。
struct PresetCover: Identifiable, Equatable {
    let id: String
    let name: String
    let assetName: String
    let palette: CoverPalette

    var image: UIImage? { UIImage(named: assetName) }

    static func == (lhs: PresetCover, rhs: PresetCover) -> Bool {
        lhs.id == rhs.id
    }

    static let all: [PresetCover] = [
        make("sunrise", "日出", deep: 0x3E5A54,
             mid: 0xC47A42, accent: 0xF2A65A),
        make("moonrise", "月升", deep: 0x1B2742,
             mid: 0x46587E, accent: 0xE9E4D2),
        make("waves", "波纹", deep: 0x1E4A44,
             mid: 0x3E7C74, accent: 0xBFDCD2),
        make("mountains", "远山", deep: 0x24382A,
             mid: 0x55705C, accent: 0xE4B15C),
        make("bridge", "睡莲桥", deep: 0x2C4A38,
             mid: 0x5E8C72, accent: 0xDCE8D8),
        make("lotus", "莲", deep: 0x1C3D30,
             mid: 0x2F5D4C, accent: 0xF0CBD8),
        make("fog", "雾", deep: 0x3A4238,
             mid: 0x8E968C, accent: 0xEFE9DA),
        make("stars", "星", deep: 0x141A30,
             mid: 0x333C5E, accent: 0xF2D98C),
        make("willow", "垂柳", deep: 0x33482A,
             mid: 0x7C9A6E, accent: 0xE4EAD2),
        make("wheat", "麦穗", deep: 0x5C4214,
             mid: 0xC99B4E, accent: 0xF2E3BC),
        make("iris", "鸢尾", deep: 0x372C52,
             mid: 0x6E5E94, accent: 0xC9B8E4),
        make("arch", "拱窗", deep: 0x3A2A1E,
             mid: 0x8C6A52, accent: 0xF2DCAE),
    ]

    static func byID(_ id: String) -> PresetCover? {
        all.first { $0.id == id }
    }

    private static func make(_ id: String, _ name: String,
                             deep: UInt32, mid: UInt32,
                             accent: UInt32) -> PresetCover {
        func blend(_ a: UInt32, _ b: UInt32,
                   _ t: Double) -> UInt32 {
            func ch(_ v: UInt32, _ s: UInt32) -> Double {
                Double((v >> s) & 0xFF)
            }
            var out: UInt32 = 0
            for s in [16, 8, 0] as [UInt32] {
                let v = ch(a, s) + (ch(b, s) - ch(a, s)) * t
                out |= UInt32(v.rounded()) << s
            }
            return out
        }
        // 暗调网格：deep→mid→accent 三档，环境光不断档
        let mesh: [UInt32] = [
            deep, blend(deep, mid, 0.55), mid,
            blend(deep, mid, 0.3), blend(mid, accent, 0.35),
            blend(mid, accent, 0.6),
            blend(deep, 0x000000, 0.35), deep,
            blend(deep, mid, 0.45),
        ]
        return PresetCover(
            id: id, name: name,
            assetName: "CoverPreset"
                + id.prefix(1).uppercased() + id.dropFirst(),
            palette: CoverPalette(
                name: "预制·\(name)",
                meshColors: mesh.map { Color(hex: $0) },
                ambientGlowColor: Color(hex: mid),
                cardBottomMeltColor:
                    Color(hex: blend(deep, 0x000000, 0.3)),
                accentColor: Color(hex: accent)))
    }
}

// MARK: - 选择存储 API（B/C 线适配点）

extension MidiCoverArtEngine {

    private static func presetDefaultsKey(
        _ target: CoverTarget) -> String {
        "coverPresetV1|\(target.storageKey)"
    }

    private static func postSelectionChange(
        _ target: CoverTarget) {
        NotificationCenter.default.post(
            name: .coverSelectionDidChange, object: nil,
            userInfo: ["storageKey": target.storageKey])
    }

    /// 该目标已选的预制封面（未选/已下架 id 返回 nil）
    static func preset(for target: CoverTarget)
        -> PresetCover? {
        guard let id = UserDefaults.standard.string(
            forKey: presetDefaultsKey(target)) else {
            return nil
        }
        return PresetCover.byID(id)
    }

    /// 选预制封面（nil = 清除预制选择）。
    /// 注意优先级：自定义图存在时预制图不生效，
    /// 调用方（选择器）须先让用户确认移除自定义图，
    /// 本 API 不擅自删用户图。
    static func setPreset(_ preset: PresetCover?,
                          for target: CoverTarget) {
        let key = presetDefaultsKey(target)
        if let preset {
            UserDefaults.standard.set(preset.id, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
        postSelectionChange(target)
    }

    /// 自定义图文件：单曲沿用旧 `<fingerprint>_custom.jpg`；
    /// 歌单/专辑 id 可能含路径不安全字符，用确定性哈希
    /// 命名（同 id 恒同文件），后缀同为 `_custom.jpg`
    /// 以便 clearCache 统一保留。
    static func customURL(for target: CoverTarget) -> URL {
        switch target {
        case .track(let fingerprint):
            return customURL(fingerprint: fingerprint)
        case .playlist, .album:
            let hash = String(coverHash(target.storageKey),
                              radix: 16)
            let prefix = target.storageKey.hasPrefix("playlist:")
                ? "pl" : "al"
            return cacheDirectory.appendingPathComponent(
                "\(prefix)_\(hash)_custom.jpg")
        }
    }

    static func hasCustomCover(for target: CoverTarget)
        -> Bool {
        FileManager.default.fileExists(
            atPath: customURL(for: target).path)
    }

    /// 删除自定义图（预制/模板选择保留，删后按优先级
    /// 落到下一级）。删失败返回 false，不假装已恢复。
    @discardableResult
    static func removeCustomCover(for target: CoverTarget)
        -> Bool {
        let url = customURL(for: target)
        guard FileManager.default.fileExists(
            atPath: url.path) else {
            postSelectionChange(target)
            return true
        }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            return false
        }
        postSelectionChange(target)
        return true
    }

    /// 恢复默认：清自定义图 + 预制选择，单曲连模板
    /// 覆盖一并清（回到程序化自动）。任一步失败返回
    /// false 且已清部分不回滚，界面据返回值提示。
    @discardableResult
    static func resetCoverToDefault(for target: CoverTarget)
        -> Bool {
        setPreset(nil, for: target)
        if case .track(let fingerprint) = target {
            setTemplateOverride(nil, fingerprint: fingerprint)
        }
        return removeCustomCover(for: target)
    }

    /// 优先级解析：自定义 > 预制 > 模板 > 自动。
    /// 模板覆盖只有单曲有，歌单/专辑传 nil。
    static func selection(for target: CoverTarget,
                          template: CoverTemplate? = nil)
        -> CoverSelection {
        if hasCustomCover(for: target) { return .custom }
        if let preset = preset(for: target) {
            return .preset(preset)
        }
        if let template { return .template(template) }
        return .automatic
    }

    /// 单曲便捷解析（自动带模板覆盖）
    static func selection(fingerprint: String)
        -> CoverSelection {
        selection(for: .track(fingerprint: fingerprint),
                  template: templateOverride(
                      fingerprint: fingerprint))
    }

    /// 生效图 + 配套色盘（自定义/预制才有图；
    /// 模板/自动返回 nil，调用方走程序化绘制）。
    /// 自定义图读盘+降采样在后台，不堵主线程。
    static func loadResolvedImage(for target: CoverTarget)
        async -> (image: UIImage, palette: CoverPalette)? {
        if hasCustomCover(for: target) {
            let url = customURL(for: target)
            return await Task.detached(priority: .utility)
            { () -> (image: UIImage, palette: CoverPalette)? in
                guard let data = try? Data(contentsOf: url),
                      let image = downsampledImage(data: data)
                else { return nil }
                return (image, CoverPalette
                    .fromCustomImage(image))
            }.value
        }
        if let preset = preset(for: target),
           let image = preset.image {
            return (image, preset.palette)
        }
        return nil
    }

    /// 保存自定义封面：方形居中裁（裁切视图已裁时
    /// 为恒等）→ 长边降采样 ≤1024 → JPEG 0.85 落盘。
    /// 成功返回兜底色盘，写盘失败返回 nil 不假装。
    static func saveCustomCover(image: UIImage,
                                for target: CoverTarget)
        async -> CoverPalette? {
        guard let square = squareCropped(image, maxSide: 1024)
        else { return nil }
        let palette = CoverPalette.fromCustomImage(square)
        guard let stored = square.jpegData(
            compressionQuality: 0.85) else { return nil }
        let url = customURL(for: target)
        let written = await Task.detached(
            priority: .utility) {
            (try? stored.write(to: url, options: .atomic)) != nil
                && FileManager.default
                    .fileExists(atPath: url.path)
        }.value
        guard written else { return nil }
        postSelectionChange(target)
        return palette
    }

    /// 方形居中裁 + 降采样（长边 ≤ maxSide），
    /// 方向已烘焙进像素（cgImage 裁切不带 orientation）。
    static func squareCropped(_ image: UIImage,
                              maxSide: CGFloat) -> UIImage? {
        let normalized: UIImage
        if image.imageOrientation == .up {
            normalized = image
        } else {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            normalized = UIGraphicsImageRenderer(
                size: image.size, format: format).image { _ in
                image.draw(in: CGRect(origin: .zero,
                                      size: image.size))
            }
        }
        guard let cg = normalized.cgImage else { return nil }
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        let side = min(w, h)
        let rect = CGRect(x: (w - side) / 2, y: (h - side) / 2,
                          width: side, height: side)
        guard let cropped = cg.cropping(to: rect) else {
            return nil
        }
        let outSide = min(side, maxSide)
        if outSide == side {
            return UIImage(cgImage: cropped)
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(
            size: CGSize(width: outSide, height: outSide),
            format: format).image { _ in
            UIImage(cgImage: cropped).draw(
                in: CGRect(x: 0, y: 0,
                           width: outSide, height: outSide))
        }
    }

    // MARK: 同步预留（预制选择可移植记录）

    /// 导出全部预制选择（供 LibrarySync 加可选字段时
    /// 接入；自定义图不导出，见文件头同步边界）。
    static func exportCoverSelections()
        -> [CoverSelectionRecord] {
        let prefix = "coverPresetV1|"
        return UserDefaults.standard.dictionaryRepresentation()
            .compactMap { key, value in
                guard key.hasPrefix(prefix),
                      let id = value as? String,
                      PresetCover.byID(id) != nil else {
                    return nil
                }
                return CoverSelectionRecord(
                    targetKey: String(key.dropFirst(prefix.count)),
                    presetID: id)
            }
            .sorted { $0.targetKey < $1.targetKey }
    }

    /// 导入预制选择记录（未知 preset id 跳过不落盘，
    /// 防旧端写坏新端选择）。返回实际应用条数。
    @discardableResult
    static func applyCoverSelections(
        _ records: [CoverSelectionRecord]) -> Int {
        var applied = 0
        for record in records
        where PresetCover.byID(record.presetID) != nil {
            UserDefaults.standard.set(
                record.presetID,
                forKey: "coverPresetV1|\(record.targetKey)")
            applied += 1
        }
        if applied > 0 {
            NotificationCenter.default.post(
                name: .coverSelectionDidChange, object: nil,
                userInfo: ["storageKey": "*"])
        }
        return applied
    }
}

/// 预制选择同步记录（Codable，字段只增不改）
struct CoverSelectionRecord: Codable, Equatable {
    /// CoverTarget.storageKey（track:/playlist:/album:）
    var targetKey: String
    var presetID: String
}

// MARK: - 目标封面视图（歌单/专辑代表封面接入点）

/// 显示目标生效封面：自定义/预制有图直接显示，
/// 否则显示调用方 fallback（如代表曲 CoverArtView）。
/// 选择变化通知自动刷新，B 线无需手动失效。
struct CoverTargetImageView<Fallback: View>: View {
    let target: CoverTarget
    var onPalette: ((CoverPalette) -> Void)? = nil
    @ViewBuilder let fallback: () -> Fallback

    @State private var resolved: UIImage?
    @State private var loadToken = 0

    var body: some View {
        Group {
            if let resolved {
                Image(uiImage: resolved)
                    .resizable()
                    .scaledToFill()
            } else {
                fallback()
            }
        }
        .task(id: "\(target.storageKey)|\(loadToken)") {
            let hit = await MidiCoverArtEngine
                .loadResolvedImage(for: target)
            guard !Task.isCancelled else { return }
            resolved = hit?.image
            if let hit { onPalette?(hit.palette) }
        }
        .onReceive(NotificationCenter.default.publisher(
            for: .coverSelectionDidChange)) { note in
            let key = note.userInfo?["storageKey"] as? String
            if key == target.storageKey || key == "*" {
                loadToken += 1
            }
        }
    }
}

// MARK: - 方形裁切（拖动 + 缩放 + 预览确认）

/// 自定义封面方形裁切：拖动平移、双指缩放，
/// 方框内即最终封面，确认回调裁好图（≤1024）。
struct CoverCropView: View {
    let image: UIImage
    let onConfirm: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var offset: CGSize = .zero
    @State private var dragStart: CGSize = .zero
    @State private var zoom: CGFloat = 1
    @State private var zoomStart: CGFloat = 1
    /// 方框实际边长（pt），裁切换算与 offset 同口径
    @State private var windowSide: CGFloat = 320

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                let side = min(geo.size.width - 40,
                               geo.size.height - 160)
                VStack(spacing: 18) {
                    Spacer(minLength: 0)
                    cropWindow(side: side)
                    Text("拖动调整位置，双指缩放")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.inkSecondary)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity)
            }
            .background(DesignTokens.canvas)
            .navigationTitle("裁切封面")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("使用这张") {
                        if let cropped = croppedImage() {
                            onConfirm(cropped)
                        }
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }

    private func cropWindow(side: CGFloat) -> some View {
        // 基准缩放：短边恰好铺满方框；zoom 只放大不缩小，
        // 平移钳制在图不露边范围内（见 clampedOffset）
        let base = side / min(image.size.width, image.size.height)
        let scale = base * zoom
        return ZStack {
            Image(uiImage: image)
                .resizable()
                .frame(width: image.size.width * scale,
                       height: image.size.height * scale)
                .offset(offset)
        }
        .frame(width: side, height: side)
        .clipped()
        .onAppear { windowSide = side }
        .onChange(of: side) { _, new in windowSide = new }
        .overlay(
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(DesignTokens.glassStroke,
                              lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .gesture(
            DragGesture()
                .onChanged { value in
                    offset = clamped(
                        CGSize(width: dragStart.width
                                   + value.translation.width,
                               height: dragStart.height
                                   + value.translation.height),
                        side: side)
                }
                .onEnded { _ in dragStart = offset })
        .simultaneousGesture(
            MagnificationGesture()
                .onChanged { value in
                    zoom = min(max(zoomStart * value, 1), 4)
                    offset = clamped(offset, side: side)
                }
                .onEnded { _ in
                    zoomStart = zoom
                    dragStart = offset
                })
    }

    private func clamped(_ value: CGSize,
                         side: CGFloat) -> CGSize {
        let base = side / min(image.size.width, image.size.height)
        let scale = base * zoom
        let maxX = max((image.size.width * scale - side) / 2, 0)
        let maxY = max((image.size.height * scale - side) / 2, 0)
        return CGSize(
            width: min(max(value.width, -maxX), maxX),
            height: min(max(value.height, -maxY), maxY))
    }

    /// 方框映射回原图像素裁切：显示缩放 k=base*zoom，
    /// 方框边长对应原图 side/k 像素，中心随 offset 反移。
    private func croppedImage() -> UIImage? {
        // 方向先烘焙进像素，cgImage 裁切坐标才与显示一致
        let upright: UIImage
        if image.imageOrientation == .up {
            upright = image
        } else {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            upright = UIGraphicsImageRenderer(
                size: image.size, format: format).image { _ in
                image.draw(in: CGRect(origin: .zero,
                                      size: image.size))
            }
        }
        guard let cg = upright.cgImage else { return nil }
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        let short = min(w, h)
        // 显示缩放 k（pt/原图像素）；方框对应原图
        // windowSide/k = short/zoom 边长，中心随
        // offset 反向平移 offset/k 像素
        let k = windowSide / short * zoom
        let cropSide = short / zoom
        let cx = w / 2 - offset.width / k
        let cy = h / 2 - offset.height / k
        let rect = CGRect(x: cx - cropSide / 2,
                          y: cy - cropSide / 2,
                          width: cropSide, height: cropSide)
        guard let cropped = cg.cropping(to: rect) else {
            return nil
        }
        return MidiCoverArtEngine.squareCropped(
            UIImage(cgImage: cropped), maxSide: 1024)
    }
}

// MARK: - 封面选择器（B 线直接挂 sheet）

/// 封面选择视图：预制网格 + 自定义（相册/文件）+
/// 恢复默认。参数化 target，变化经 onChange 回调
/// 当前 CoverSelection；不选不改，点选即持久化生效。
struct CoverPickerView: View {
    let target: CoverTarget
    var title: String = "选择封面"
    var onChange: ((CoverSelection) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    @State private var selection: CoverSelection = .automatic
    @State private var customThumb: UIImage?
    @State private var showPhotoPicker = false
    @State private var photoItem: PhotosPickerItem?
    @State private var cropItem: CropImageItem?
    @State private var pendingPreset: PresetCover?
    @State private var errorText: String?

    private let columns = Array(
        repeating: GridItem(.flexible(), spacing: 12), count: 4)

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    presetGrid
                    customSection
                    if selection != .automatic {
                        Button(role: .destructive) {
                            resetDefault()
                        } label: {
                            Label("恢复默认封面",
                                  systemImage: "arrow.uturn.backward")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                    if let errorText {
                        Text(errorText)
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.danger)
                    }
                }
                .padding(20)
            }
            .background(DesignTokens.canvas)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
        .task { await refresh() }
        .photosPicker(isPresented: $showPhotoPicker,
                      selection: $photoItem, matching: .images)
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(
                        type: Data.self),
                   let image = MidiCoverArtEngine
                        .downsampledImage(data: data,
                                          maxPixel: 2048) {
                    cropItem = CropImageItem(image: image)
                } else {
                    errorText = "这张图读不出来，换一张试试"
                }
                photoItem = nil
            }
        }
        .sheet(item: $cropItem) { item in
            CoverCropView(image: item.image) { cropped in
                Task { await saveCustom(cropped) }
            }
        }
        .confirmationDialog(
            "切换到预制封面将移除当前自定义封面",
            isPresented: Binding(
                get: { pendingPreset != nil },
                set: { if !$0 { pendingPreset = nil } }),
            titleVisibility: .visible) {
            Button("移除并切换", role: .destructive) {
                if let preset = pendingPreset {
                    applyPreset(preset, removingCustom: true)
                }
                pendingPreset = nil
            }
            Button("取消", role: .cancel) {
                pendingPreset = nil
            }
        }
    }

    private var presetGrid: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("预制封面")
                .font(.headline)
                .foregroundStyle(DesignTokens.ink)
            // 预制格限宽 560：iPad sheet 格不再
            // 涨到 155，手机 4 列口径不变
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(PresetCover.all) { preset in
                    Button {
                        tapPreset(preset)
                    } label: {
                        VStack(spacing: 6) {
                            presetThumb(preset)
                            Text(preset.name)
                                .font(.caption)
                                .foregroundStyle(
                                    DesignTokens.inkSecondary)
                        }
                    }
                    .buttonStyle(SubtlePressButtonStyle())
                    .accessibilityLabel("预制封面 \(preset.name)")
                }
            }
            .frame(maxWidth: 560, alignment: .leading)
        }
    }

    private func presetThumb(_ preset: PresetCover)
        -> some View {
        let selected = selection == .preset(preset)
        return Group {
            if let image = preset.image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                DesignTokens.card
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(
                    selected ? DesignTokens.methodSelectionRing
                        : DesignTokens.glassStroke,
                    lineWidth: selected ? 2.5 : 0.5))
        .overlay(alignment: .topTrailing) {
            if selected {
                Image(systemName: "checkmark.circle.fill")
                    // 白底对勾恒深档，深色不用浅值
                    .foregroundStyle(DesignTokens.accentDeep)
                    .background(Circle().fill(.white))
                    .padding(5)
            }
        }
    }

    private var customSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("自定义封面")
                .font(.headline)
                .foregroundStyle(DesignTokens.ink)
            HStack(spacing: 12) {
                if let customThumb {
                    Image(uiImage: customThumb)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 72, height: 72)
                        .clipShape(RoundedRectangle(
                            cornerRadius: 14))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14)
                                .strokeBorder(
                                    selection == .custom
                                        ? DesignTokens.accent
                                        : DesignTokens.glassStroke,
                                    lineWidth: selection == .custom
                                        ? 2.5 : 0.5))
                }
                VStack(spacing: 10) {
                    Button {
                        showPhotoPicker = true
                    } label: {
                        Label("从相册选择",
                              systemImage: "photo.on.rectangle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    Button {
                        pickFromFiles()
                    } label: {
                        Label("从文件选择",
                              systemImage: "folder")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }
            if selection == .custom {
                Text("当前使用自定义封面")
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.inkSecondary)
            }
        }
    }

    // MARK: 动作

    private func refresh() async {
        selection = MidiCoverArtEngine.selection(
            for: target,
            template: templateIfTrack)
        if MidiCoverArtEngine.hasCustomCover(for: target) {
            let url = MidiCoverArtEngine.customURL(for: target)
            customThumb = await Task.detached(
                priority: .utility) { () -> UIImage? in
                guard let data = try? Data(contentsOf: url)
                else { return nil }
                return MidiCoverArtEngine.downsampledImage(
                    data: data, maxPixel: 256)
            }.value
        } else {
            customThumb = nil
        }
    }

    private var templateIfTrack: CoverTemplate? {
        if case .track(let fingerprint) = target {
            return MidiCoverArtEngine.templateOverride(
                fingerprint: fingerprint)
        }
        return nil
    }

    private func tapPreset(_ preset: PresetCover) {
        errorText = nil
        if selection == .custom {
            // 自定义盖着预制，切换须先确认移除，不静默删图
            pendingPreset = preset
        } else {
            applyPreset(preset, removingCustom: false)
        }
    }

    private func applyPreset(_ preset: PresetCover,
                             removingCustom: Bool) {
        if removingCustom,
           !MidiCoverArtEngine.removeCustomCover(for: target) {
            errorText = "自定义封面没删掉，预制封面未切换"
            return
        }
        MidiCoverArtEngine.setPreset(preset, for: target)
        selection = .preset(preset)
        if removingCustom { customThumb = nil }
        onChange?(selection)
    }

    private func pickFromFiles() {
        // 侧载环境 .fileImporter 静默失败，走既有
        // DocumentPicker（asCopy 副本，无需安全作用域）
        DocumentPicker.shared.present(
            types: [.image], allowsMultiple: false) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first,
                      let data = try? Data(contentsOf: url),
                      let image = MidiCoverArtEngine
                        .downsampledImage(data: data,
                                          maxPixel: 2048)
                else {
                    errorText = "这个文件读不出来，换一张试试"
                    return
                }
                cropItem = CropImageItem(image: image)
            case .failure(let error):
                if (error as NSError).code
                    != NSUserCancelledError {
                    errorText = "打开文件失败："
                        + error.localizedDescription
                }
            }
        }
    }

    private func saveCustom(_ cropped: UIImage) async {
        let palette = await MidiCoverArtEngine.saveCustomCover(
            image: cropped, for: target)
        guard palette != nil else {
            errorText = "封面没保存上，再试一次"
            return
        }
        errorText = nil
        customThumb = cropped
        selection = .custom
        onChange?(selection)
    }

    private func resetDefault() {
        guard MidiCoverArtEngine.resetCoverToDefault(
            for: target) else {
            errorText = "没恢复成功，自定义封面还在"
            return
        }
        errorText = nil
        customThumb = nil
        selection = .automatic
        onChange?(selection)
    }
}

/// 裁切 sheet 的 Identifiable 包装（同图重复选
/// 也能再呈现，不给 UIImage 加全局扩展）
private struct CropImageItem: Identifiable {
    let id = UUID()
    let image: UIImage
}
