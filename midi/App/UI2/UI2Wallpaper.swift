import CoreImage
import ImageIO
import PhotosUI
import SwiftUI
import UIKit

// MARK: - 自定义壁纸（双端口径，与安卓 Ui2Wallpaper.kt 对齐）
//
// 相册选图（PhotosPicker）→ 降采样长边 ≤2048、JPEG 落
// Documents/ui2_wallpaper.jpg；模糊/压暗 0~100 与
// 裁切取景（cropZoom 1~3、focusX/Y 0~1）存
// UserDefaults。画布层 UI2Backdrop / 工作室 backdrop 叠
// UI2WallpaperBackdropLayer 真生效，重启保留。
// 窗口模糊是另一条（DesktopStore.blurPercent 0~100，
// 默认 25），勿混；无壁纸时窗口模糊层全关
// （Theme.blurMaterial nil / windowGlass 实底）。

@MainActor
final class UI2WallpaperStore: ObservableObject {
    static let shared = UI2WallpaperStore()

    /// 默认模糊 40（旧 10 在 640 预模糊图上半径
    /// 仅 2.2px，叠遮罩后看不出糊；现映射加强
    /// 后默认半径 18px，见 preBlurred）。
    static let defaultBlur: Double = 40
    static let defaultDim: Double = 30
    static let defaultCropZoom: Double = 1
    static let defaultFocus: Double = 0.5
    static let maxCropZoom: Double = 3

    private enum Key {
        static let hasImage = "ui2WallpaperHasImage"
        static let blur = "ui2WallpaperBlurPercent"
        static let dim = "ui2WallpaperDimPercent"
        static let cropZoom = "ui2WallpaperCropZoom"
        static let focusX = "ui2WallpaperFocusX"
        static let focusY = "ui2WallpaperFocusY"
        static let blurDefaultV2 = "ui2WallpaperBlurDefaultV2"
    }

    /// 无壁纸零模糊层判定快照：非 MainActor
    /// 上下文（Theme.Palette）读持久化标记，
    /// 不跨隔离。标记与 image 同步写
    /// （导入置 true、恢复默认/文件丢失置 false）。
    nonisolated static var hasImageSnapshot: Bool {
        UserDefaults.standard.bool(
            forKey: "ui2WallpaperHasImage")
    }

    @Published private(set) var image: UIImage?
    /// 预模糊低清图：导入/改模糊时后台 CoreImage
    /// 一次渲染（长边 ≤640，糊了看不出），画布层
    /// 直接贴图不再挂全屏 .blur 逐帧 GPU 高斯，
    /// 这是发热大头。nil 时回退原图。
    @Published private(set) var displayImage: UIImage?
    /// 壁纸模糊 0~100，默认 10（轻糊保文字对比）
    @Published private(set) var blurPercent: Double
    /// 壁纸压暗 0~100，默认 30
    @Published private(set) var dimPercent: Double
    /// 裁切缩放 1~3（1 = 恰好铺满取景框）
    @Published private(set) var cropZoom: Double
    /// 取景焦点 0~1（0 左/上边缘，1 右/下边缘，
    /// 0.5 居中）；backdrop 与设置预览同口径
    @Published private(set) var focusX: Double
    @Published private(set) var focusY: Double

    private var renderTask: Task<Void, Never>?
    private var renderGeneration = 0

    private init() {
        let defaults = UserDefaults.standard
        // 先用局部变量算完再赋值：init 未完成前
        // 读 self.blurPercent 编译不过（79/81 行
        // CI 真错误），迁移逻辑只碰局部变量。
        var blur = Self.clamped(
            defaults.object(forKey: Key.blur) as? Double,
            fallback: Self.defaultBlur)
        // 一次性迁移：存量恰为旧默认 10 的抬到
        // 新默认 40（旧默认糊不可见）；显式调过
        // 其它值的原样保留，只迁这一次。
        if !defaults.bool(forKey: Key.blurDefaultV2) {
            if blur == 10 {
                blur = Self.defaultBlur
                defaults.set(blur, forKey: Key.blur)
            }
            defaults.set(true, forKey: Key.blurDefaultV2)
        }
        blurPercent = blur
        dimPercent = Self.clamped(
            defaults.object(forKey: Key.dim) as? Double,
            fallback: Self.defaultDim)
        cropZoom = Self.clampedCropZoom(
            defaults.object(forKey: Key.cropZoom) as? Double)
        focusX = Self.clampedFocus(
            defaults.object(forKey: Key.focusX) as? Double)
        focusY = Self.clampedFocus(
            defaults.object(forKey: Key.focusY) as? Double)
        if defaults.bool(forKey: Key.hasImage),
           let data = try? Data(contentsOf: Self.fileURL),
           let loaded = UIImage(data: data) {
            image = loaded
            displayImage = loaded
            scheduleRender(debounce: false)
        } else {
            image = nil
            if defaults.bool(forKey: Key.hasImage) {
                // 文件丢失/损坏：清标记回默认底，不留假壁纸
                defaults.set(false, forKey: Key.hasImage)
            }
        }
    }

    private static func clamped(_ v: Double?,
                                fallback: Double) -> Double {
        guard let v, v.isFinite else { return fallback }
        return min(100, max(0, v))
    }

    private static func clampedCropZoom(_ v: Double?)
        -> Double {
        guard let v, v.isFinite else {
            return defaultCropZoom
        }
        return min(maxCropZoom, max(1, v))
    }

    private static func clampedFocus(_ v: Double?)
        -> Double {
        guard let v, v.isFinite else { return defaultFocus }
        return min(1, max(0, v))
    }

    var isCropDefault: Bool {
        cropZoom == Self.defaultCropZoom
            && focusX == Self.defaultFocus
            && focusY == Self.defaultFocus
    }

    /// 取景拖动写入：拖动中 persist=false
    /// 只改内存实时预览，松手补 persist 落盘。
    func setCropFocus(x: Double, y: Double,
                      persist: Bool = true) {
        guard x.isFinite, y.isFinite else { return }
        focusX = min(1, max(0, x))
        focusY = min(1, max(0, y))
        if persist { persistCrop() }
    }

    func setCropZoom(_ v: Double, persist: Bool = true) {
        guard v.isFinite else { return }
        cropZoom = min(Self.maxCropZoom, max(1, v))
        if persist { persistCrop() }
    }

    func resetCrop(persist: Bool = true) {
        cropZoom = Self.defaultCropZoom
        focusX = Self.defaultFocus
        focusY = Self.defaultFocus
        if persist { persistCrop() }
    }

    private func persistCrop() {
        let defaults = UserDefaults.standard
        defaults.set(cropZoom, forKey: Key.cropZoom)
        defaults.set(focusX, forKey: Key.focusX)
        defaults.set(focusY, forKey: Key.focusY)
    }

    private static var fileURL: URL {
        FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ui2_wallpaper.jpg")
    }

    var hasImage: Bool { image != nil }

    func setBlurPercent(_ v: Double, persist: Bool = true) {
        guard v.isFinite else { return }
        blurPercent = min(100, max(0, v))
        // 拖动中不逐帧写盘，松手由滑杆补 persist
        if persist {
            UserDefaults.standard.set(
                blurPercent, forKey: Key.blur)
        }
        // 拖滑杆防抖重渲染预模糊图，不逐帧算
        scheduleRender(debounce: true)
    }

    /// 后台渲染预模糊图；代际防旧结果覆盖新值。
    private func scheduleRender(debounce: Bool) {
        guard let source = image else {
            displayImage = nil
            return
        }
        renderGeneration += 1
        let generation = renderGeneration
        let percent = blurPercent
        renderTask?.cancel()
        renderTask = Task { [weak self] in
            if debounce {
                try? await Task.sleep(for: .milliseconds(140))
                guard !Task.isCancelled else { return }
            }
            let rendered = await Task.detached(
                priority: .userInitiated) {
                Self.preBlurred(source, percent: percent)
            }.value
            guard let self, !Task.isCancelled,
                  self.renderGeneration == generation
            else { return }
            if let rendered {
                self.displayImage = rendered
            }
        }
    }

    /// 降采样到长边 640 后 CoreImage 高斯模糊一次。
    /// percent 0 直接给降采样图（画布不需要 2048）。
    private nonisolated static func preBlurred(
        _ source: UIImage, percent: Double
    ) -> UIImage? {
        let small = downscaled(source, maxDimension: 640)
        guard percent > 0.5, let cg = small.cgImage
        else { return small }
        let input = CIImage(cgImage: cg)
        // 半径映射加强：640 宽下 percent×0.45，
        // 默认 40% = 18px（旧默认 10%×0.22 仅
        // 2.2px，叠遮罩后等于没糊）、100% = 45px
        // 强糊；clamped 防边缘透底
        let radius = percent * 0.45
        guard let filter = CIFilter(
            name: "CIGaussianBlur") else { return small }
        filter.setValue(input.clampedToExtent(),
                        forKey: kCIInputImageKey)
        filter.setValue(radius, forKey: kCIInputRadiusKey)
        guard let output = filter.outputImage else {
            return small
        }
        let context = CIContext(options: [
            .useSoftwareRenderer: false])
        guard let result = context.createCGImage(
            output, from: input.extent) else { return small }
        return UIImage(cgImage: result)
    }

    func setDimPercent(_ v: Double, persist: Bool = true) {
        guard v.isFinite else { return }
        dimPercent = min(100, max(0, v))
        if persist {
            UserDefaults.standard.set(
                dimPercent, forKey: Key.dim)
        }
    }

    /// 导入相册图：ImageIO 直接生成 ≤2048 缩略图（不整图解码，
    /// HEIC/RAW/大图不易爆内存），成功才更新显示。返回 nil 表示
    /// 成功，否则为可直接展示的失败原因；失败时旧壁纸保留。
    @discardableResult
    func importImage(data: Data) -> String? {
        guard !data.isEmpty else { return "这张图是空文件，换一张试试" }
        guard data.count <= 160 * 1024 * 1024 else {
            return "这张图超过 160 MB，换一张试试"
        }
        guard let scaled = Self.thumbnail(data: data,
                                          maxDimension: 2048)
                ?? UIImage(data: data).map({
                    Self.downscaled($0, maxDimension: 2048)
                }) else {
            return "这个文件不是可识别的图片，请换 JPG、PNG 或 HEIC 图片"
        }
        guard let jpeg = scaled.jpegData(compressionQuality: 0.88),
              !jpeg.isEmpty else {
            return "图片能读，但转换壁纸失败，换一张试试"
        }
        do {
            try jpeg.write(to: Self.fileURL, options: .atomic)
        } catch {
            return "图片能读，但保存壁纸失败，请检查剩余空间后重试"
        }
        image = scaled
        displayImage = scaled
        // 新图旧取景无意义：回居中铺满再调整
        resetCrop()
        scheduleRender(debounce: false)
        UserDefaults.standard.set(true, forKey: Key.hasImage)
        return nil
    }

    private static func thumbnail(data: Data,
                                  maxDimension: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(
            data as CFData, nil),
              CGImageSourceGetCount(source) > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(
            source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cgImage)
    }

    /// 恢复默认：删图 + 模糊/压暗/取景回默认，
    /// 画布回套装底（无壁纸零模糊层）。
    func reset() {
        try? FileManager.default.removeItem(at: Self.fileURL)
        renderTask?.cancel()
        renderGeneration += 1
        image = nil
        displayImage = nil
        blurPercent = Self.defaultBlur
        dimPercent = Self.defaultDim
        resetCrop()
        let defaults = UserDefaults.standard
        defaults.set(false, forKey: Key.hasImage)
        defaults.set(blurPercent, forKey: Key.blur)
        defaults.set(dimPercent, forKey: Key.dim)
    }

    private nonisolated static func downscaled(_ image: UIImage,
                                   maxDimension: CGFloat) -> UIImage {
        let size = image.size
        let longest = max(size.width, size.height)
        guard longest > maxDimension, longest > 0 else {
            // 仍重绘一次把 EXIF 方向烘焙进像素，防躺倒
            return redrawn(image, size: size)
        }
        let scale = maxDimension / longest
        return redrawn(image, size: CGSize(
            width: (size.width * scale).rounded(),
            height: (size.height * scale).rounded()))
    }

    private nonisolated static func redrawn(_ image: UIImage,
                                size: CGSize) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(
            size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }
}

// MARK: - 画布壁纸层

/// 按取景框铺满的壁纸图：fill 基础尺寸 ×
/// cropZoom 放大，focusX/Y 决定露哪一块
/// （0 露左/上边缘、1 露右/下边缘、0.5 居中）。
/// backdrop 与设置预览共用同一取景数学，
/// 预览拖到哪、画布就露哪（框宽高比不同，
/// 焦点语义一致）。1.04 基础放大防预模糊
/// 边缘透底，与旧 scaleEffect 同口径并入尺寸。
struct UI2WallpaperFramedImage: View {
    let image: UIImage
    var zoom: Double
    var focusX: Double
    var focusY: Double

    var body: some View {
        GeometryReader { geo in
            let size = Self.framedSize(
                imageSize: image.size,
                container: geo.size, zoom: zoom)
            Image(uiImage: image)
                .resizable()
                .frame(width: size.width,
                       height: size.height)
                .position(
                    x: geo.size.width / 2
                        + (0.5 - focusX) * max(
                            0, size.width - geo.size.width),
                    y: geo.size.height / 2
                        + (0.5 - focusY) * max(
                            0, size.height - geo.size.height))
        }
        .clipped()
    }

    static func framedSize(imageSize: CGSize,
                           container: CGSize,
                           zoom: Double) -> CGSize {
        guard imageSize.width > 0, imageSize.height > 0,
              container.width > 0, container.height > 0
        else { return container }
        let scale = max(container.width / imageSize.width,
                        container.height / imageSize.height)
            * CGFloat(max(1, zoom)) * 1.04
        return CGSize(width: imageSize.width * scale,
                      height: imageSize.height * scale)
    }
}

/// 铺满画布的壁纸层：按 cropZoom/focus 取景 +
/// 预模糊图直贴（不再全屏 .blur 逐帧算）+ 压暗罩。
/// 无壁纸时为空视图，画布零模糊层。
struct UI2WallpaperBackdropLayer: View {
    @ObservedObject private var store = UI2WallpaperStore.shared

    var body: some View {
        if let image = store.displayImage ?? store.image {
            UI2WallpaperFramedImage(
                image: image, zoom: store.cropZoom,
                focusX: store.focusX, focusY: store.focusY)
                .saturation(DesignTokens.isMono ? 0 : 1)
                .overlay(
                    Color.black.opacity(
                        store.dimPercent / 100 * 0.85))
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
    }
}

// MARK: - 设置区

/// 设置页外观组「桌面壁纸」区：相册选图、预览
/// 拖动取景 + 双指缩放（双击复位）、模糊/压暗
/// 0~100 滑杆（实时生效）、恢复默认。
struct UI2WallpaperSettingsSection: View {
    @ObservedObject private var store = UI2WallpaperStore.shared
    @State private var showPicker = false
    @State private var photoItem: PhotosPickerItem?
    @State private var status: String?
    /// 手势起始快照：拖动/缩放以起始焦点与
    /// 缩放为基准换算，松手落盘清快照。
    @State private var dragStartFocus: (x: Double, y: Double)?
    @State private var magnifyStartZoom: Double?

    private var isDefaultState: Bool {
        !store.hasImage
            && store.blurPercent
                == UI2WallpaperStore.defaultBlur
            && store.dimPercent
                == UI2WallpaperStore.defaultDim
            && store.isCropDefault
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("桌面壁纸")
                .scaledFont(size: 15, weight: .medium, relativeTo: .body)
                .foregroundStyle(DesignTokens.ink)
            // 预览与手机屏同比例（420:912）：
            // 旧版整宽 110 高的横条预览与竖屏
            // 画布取景完全对不上，拖到哪实际
            // 露哪全靠猜（kotiya 真机）。
            HStack(alignment: .top, spacing: 16) {
                preview
                    .frame(width: 148, height: 322)
                VStack(alignment: .leading,
                       spacing: 12) {
                    if store.hasImage {
                        Text("拖动预览调整取景，双指缩放，双击复位")
                            .scaledFont(size: 12, relativeTo: .footnote)
                            .foregroundStyle(DesignTokens.inkSecondary)
                    }
                    Button("从相册选择") {
                        showPicker = true
                    }
                    .scaledFont(size: 14, weight: .semibold, relativeTo: .body)
                    .foregroundStyle(DesignTokens.primaryInk)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .liquidGlassButton(in: Capsule(), tint: DesignTokens.primaryFill)
                    .textButtonHitTarget()
                    Button("恢复默认") {
                        store.reset()
                        status = "已恢复默认"
                    }
                    .scaledFont(size: 14, weight: .semibold, relativeTo: .body)
                    .foregroundStyle(DesignTokens.ink)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(DesignTokens.cardStrong,
                                in: Capsule())
                    .overlay(Capsule().stroke(
                        DesignTokens.glassStroke,
                        lineWidth: DesignTokens.glassStrokeWidth))
                    .textButtonHitTarget()
                    .disabled(isDefaultState)
                    .opacity(isDefaultState ? 0.55 : 1)
                    sliderRow("壁纸模糊",
                              value: store.blurPercent,
                              set: {
                                  store.setBlurPercent(
                                      $0, persist: false)
                              },
                              commit: {
                                  store.setBlurPercent(
                                      store.blurPercent)
                              })
                    sliderRow("壁纸压暗",
                              value: store.dimPercent,
                              set: {
                                  store.setDimPercent(
                                      $0, persist: false)
                              },
                              commit: {
                                  store.setDimPercent(
                                      store.dimPercent)
                              })
                    if let status {
                        Text(status)
                            .scaledFont(size: 12, relativeTo: .footnote)
                            .foregroundStyle(DesignTokens.inkSecondary)
                    }
                }
                .buttonStyle(PressScaleButtonStyle())
                .frame(maxWidth: .infinity,
                       alignment: .leading)
            }
        }
        .photosPicker(isPresented: $showPicker,
                      selection: $photoItem,
                      matching: .images,
                      preferredItemEncoding: .compatible)
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task {
                do {
                    guard let data = try await item.loadTransferable(
                        type: Data.self) else {
                        status = "没有读到这张图，请重新选择"
                        photoItem = nil
                        return
                    }
                    status = store.importImage(data: data)
                        ?? "壁纸已应用"
                } catch {
                    status = "这张图还没下载到本机，请在相册里打开它后再选"
                }
                photoItem = nil
            }
        }
    }

    private var preview: some View {
        GeometryReader { geo in
            ZStack {
                RoundedRectangle(cornerRadius: 14,
                                 style: .continuous)
                    .fill(DesignTokens.cardStrong)
                if let image = store.displayImage
                    ?? store.image {
                    UI2WallpaperFramedImage(
                        image: image, zoom: store.cropZoom,
                        focusX: store.focusX,
                        focusY: store.focusY)
                        .saturation(
                            DesignTokens.isMono ? 0 : 1)
                        .overlay(Color.black.opacity(
                            store.dimPercent / 100 * 0.85))
                } else {
                    Text("未设置壁纸")
                        .scaledFont(size: 12,
                                    relativeTo: .footnote)
                        .foregroundStyle(
                            DesignTokens.inkSecondary)
                }
            }
            .frame(width: geo.size.width,
                   height: geo.size.height)
            .clipShape(RoundedRectangle(
                cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(
                cornerRadius: 14, style: .continuous)
                .stroke(DesignTokens.glassStroke,
                        lineWidth:
                            DesignTokens.glassStrokeWidth))
            .contentShape(RoundedRectangle(
                cornerRadius: 14, style: .continuous))
            // 取景手势只在有壁纸时挂：无图预览
            // 不吞设置页滚动
            .gesture(store.hasImage
                     ? cropGesture(container: geo.size)
                     : nil)
            .onTapGesture(count: 2) {
                if store.hasImage { store.resetCrop() }
            }
            .accessibilityLabel(store.hasImage
                ? "壁纸预览，拖动调整取景，双指缩放"
                : "未设置壁纸")
            .accessibilityAdjustableAction { direction in
                guard store.hasImage else { return }
                switch direction {
                case .increment:
                    store.setCropZoom(store.cropZoom + 0.25)
                case .decrement:
                    store.setCropZoom(store.cropZoom - 0.25)
                @unknown default:
                    break
                }
            }
        }
    }

    /// 预览取景手势：拖动 1:1 跟手换算焦点
    /// （位移 / 该轴溢出量，溢出为零的轴不动），
    /// 双指缩放以起始 cropZoom 为基准；
    /// 拖动中只改内存，松手落盘。
    private func cropGesture(container: CGSize)
        -> some Gesture {
        let drag = DragGesture(minimumDistance: 2)
            .onChanged { value in
                if dragStartFocus == nil {
                    dragStartFocus = (store.focusX,
                                      store.focusY)
                }
                guard let start = dragStartFocus,
                      let image = store.displayImage
                          ?? store.image else { return }
                let framed = UI2WallpaperFramedImage
                    .framedSize(imageSize: image.size,
                                container: container,
                                zoom: store.cropZoom)
                let overflowX = framed.width
                    - container.width
                let overflowY = framed.height
                    - container.height
                store.setCropFocus(
                    x: overflowX > 1
                        ? start.x - Double(
                            value.translation.width
                                / overflowX)
                        : start.x,
                    y: overflowY > 1
                        ? start.y - Double(
                            value.translation.height
                                / overflowY)
                        : start.y,
                    persist: false)
            }
            .onEnded { _ in
                dragStartFocus = nil
                store.setCropFocus(x: store.focusX,
                                   y: store.focusY)
            }
        let magnify = MagnifyGesture()
            .onChanged { value in
                if magnifyStartZoom == nil {
                    magnifyStartZoom = store.cropZoom
                }
                guard let start = magnifyStartZoom
                else { return }
                store.setCropZoom(
                    start * Double(value.magnification),
                    persist: false)
            }
            .onEnded { _ in
                magnifyStartZoom = nil
                store.setCropZoom(store.cropZoom)
            }
        return drag.simultaneously(with: magnify)
    }

    private func sliderRow(
        _ title: String, value: Double,
        set: @escaping (Double) -> Void,
        commit: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .scaledFont(size: 14, weight: .medium, relativeTo: .body)
                    .foregroundStyle(DesignTokens.ink)
                Spacer()
                Text("\(Int(value.rounded()))%")
                    .scaledFont(size: 13, design: .monospaced, relativeTo: .subheadline)
                    .foregroundStyle(DesignTokens.inkSecondary)
            }
            AdaptiveSlider(value: Binding(get: { value }, set: set),
                   in: 0...100, step: 1,
                   onEditingChanged: { editing in
                       if !editing { commit() }
                   })
                .tint(DesignTokens.accent)
                .accessibilityLabel(title)
                .disabled(!store.hasImage)
        }
        .opacity(store.hasImage ? 1 : 0.55)
    }
}
