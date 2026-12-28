import CoreImage
import ImageIO
import PhotosUI
import SwiftUI
import UIKit

// MARK: - 自定义壁纸（双端口径，与安卓 Ui2Wallpaper.kt 对齐）
//
// 相册选图（PhotosPicker）→ 降采样长边 ≤2048、JPEG 落
// Documents/ui2_wallpaper.jpg；模糊/压暗 0~100 存
// UserDefaults。画布层 UI2Backdrop / 工作室 backdrop 叠
// UI2WallpaperBackdropLayer 真生效，重启保留。
// 窗口模糊是另一条（DesktopStore.blurPercent 0~100，
// 默认 25），勿混。

@MainActor
final class UI2WallpaperStore: ObservableObject {
    static let shared = UI2WallpaperStore()

    static let defaultBlur: Double = 10
    static let defaultDim: Double = 30

    private enum Key {
        static let hasImage = "ui2WallpaperHasImage"
        static let blur = "ui2WallpaperBlurPercent"
        static let dim = "ui2WallpaperDimPercent"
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

    private var renderTask: Task<Void, Never>?
    private var renderGeneration = 0

    private init() {
        let defaults = UserDefaults.standard
        blurPercent = Self.clamped(
            defaults.object(forKey: Key.blur) as? Double,
            fallback: Self.defaultBlur)
        dimPercent = Self.clamped(
            defaults.object(forKey: Key.dim) as? Double,
            fallback: Self.defaultDim)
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
        // 640 宽下 100% ≈ 22px 半径，观感对齐旧
        // 全屏 blur 35 封顶；clamped 防边缘透底
        let radius = percent * 0.22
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

    /// 恢复默认：删图 + 模糊/压暗回默认，画布回环境光底。
    func reset() {
        try? FileManager.default.removeItem(at: Self.fileURL)
        renderTask?.cancel()
        renderGeneration += 1
        image = nil
        displayImage = nil
        blurPercent = Self.defaultBlur
        dimPercent = Self.defaultDim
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

/// 铺满画布的壁纸层：crop 填充 + 模糊（半径 =
/// percent×0.6pt，放大防边缘透底）+ 压暗罩。
/// 无壁纸时为空视图，环境光底布原样。
struct UI2WallpaperBackdropLayer: View {
    @ObservedObject private var store = UI2WallpaperStore.shared

    var body: some View {
        if let image = store.displayImage ?? store.image {
            GeometryReader { geo in
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: geo.size.width,
                           height: geo.size.height)
                    .clipped()
                    .saturation(DesignTokens.isMono ? 0 : 1)
                    // 预模糊图直贴，不再全屏 .blur 逐帧算
                    .scaleEffect(1.04)
                    .overlay(
                        Color.black.opacity(
                            store.dimPercent / 100 * 0.85))
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
        }
    }
}

// MARK: - 设置区

/// 设置页外观组「桌面壁纸」区：相册选图、模糊/压暗
/// 0~100 滑杆（实时生效）、恢复默认，预览带当前效果。
struct UI2WallpaperSettingsSection: View {
    @ObservedObject private var store = UI2WallpaperStore.shared
    @State private var showPicker = false
    @State private var photoItem: PhotosPickerItem?
    @State private var status: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("桌面壁纸")
                .scaledFont(size: 15, weight: .medium, relativeTo: .body)
                .foregroundStyle(DesignTokens.ink)
            preview
            HStack(spacing: 10) {
                Button("从相册选择") { showPicker = true }
                    .scaledFont(size: 14, weight: .semibold, relativeTo: .body)
                    .foregroundStyle(DesignTokens.primaryInk)
                    .padding(.horizontal, DesignTokens.margin)
                    .padding(.vertical, 9)
                    .background(DesignTokens.primaryFill,
                                in: Capsule())
                    .textButtonHitTarget()
                Button("恢复默认") {
                    store.reset()
                    status = "已恢复默认"
                }
                .scaledFont(size: 14, weight: .semibold, relativeTo: .body)
                .foregroundStyle(DesignTokens.ink)
                .padding(.horizontal, DesignTokens.margin)
                .padding(.vertical, 9)
                .background(DesignTokens.cardStrong,
                            in: Capsule())
                .overlay(Capsule().stroke(
                    DesignTokens.glassStroke,
                    lineWidth: DesignTokens.glassStrokeWidth))
                .textButtonHitTarget()
                .disabled(!store.hasImage
                          && store.blurPercent
                              == UI2WallpaperStore.defaultBlur
                          && store.dimPercent
                              == UI2WallpaperStore.defaultDim)
                .opacity(store.hasImage ? 1 : 0.55)
            }
            .buttonStyle(PressScaleButtonStyle())
            sliderRow("壁纸模糊", value: store.blurPercent,
                      set: {
                          store.setBlurPercent(
                              $0, persist: false)
                      },
                      commit: {
                          store.setBlurPercent(
                              store.blurPercent)
                      })
            sliderRow("壁纸压暗", value: store.dimPercent,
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
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(DesignTokens.cardStrong)
            if let image = store.displayImage ?? store.image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity)
                    .frame(height: 110)
                    .clipped()
                    .saturation(DesignTokens.isMono ? 0 : 1)
                    .scaleEffect(1.04)
                    .overlay(Color.black.opacity(
                        store.dimPercent / 100 * 0.85))
            } else {
                Text("未设置壁纸")
                    .scaledFont(size: 12, relativeTo: .footnote)
                    .foregroundStyle(DesignTokens.inkSecondary)
            }
        }
        .frame(height: 110)
        .clipShape(RoundedRectangle(cornerRadius: 14,
                                    style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14,
                                  style: .continuous)
            .stroke(DesignTokens.glassStroke,
                    lineWidth: DesignTokens.glassStrokeWidth))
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
            Slider(value: Binding(get: { value }, set: set),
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
