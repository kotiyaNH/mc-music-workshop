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
    /// 壁纸模糊 0~100，默认 10（轻糊保文字对比）
    @Published private(set) var blurPercent: Double
    /// 壁纸压暗 0~100，默认 30
    @Published private(set) var dimPercent: Double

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

    func setBlurPercent(_ v: Double) {
        guard v.isFinite else { return }
        blurPercent = min(100, max(0, v))
        UserDefaults.standard.set(blurPercent, forKey: Key.blur)
    }

    func setDimPercent(_ v: Double) {
        guard v.isFinite else { return }
        dimPercent = min(100, max(0, v))
        UserDefaults.standard.set(dimPercent, forKey: Key.dim)
    }

    /// 导入相册图：解码、降采样、落盘，成功才更新显示；
    /// 失败返回 false 且旧壁纸原样保留。
    @discardableResult
    func importImage(data: Data) -> Bool {
        guard let decoded = UIImage(data: data) else { return false }
        let scaled = Self.downscaled(decoded, maxDimension: 2048)
        guard let jpeg = scaled.jpegData(compressionQuality: 0.88),
              (try? jpeg.write(to: Self.fileURL,
                                options: .atomic)) != nil
        else { return false }
        image = scaled
        UserDefaults.standard.set(true, forKey: Key.hasImage)
        return true
    }

    /// 恢复默认：删图 + 模糊/压暗回默认，画布回环境光底。
    func reset() {
        try? FileManager.default.removeItem(at: Self.fileURL)
        image = nil
        blurPercent = Self.defaultBlur
        dimPercent = Self.defaultDim
        let defaults = UserDefaults.standard
        defaults.set(false, forKey: Key.hasImage)
        defaults.set(blurPercent, forKey: Key.blur)
        defaults.set(dimPercent, forKey: Key.dim)
    }

    private static func downscaled(_ image: UIImage,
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

    private static func redrawn(_ image: UIImage,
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
        if let image = store.image {
            GeometryReader { geo in
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: geo.size.width,
                           height: geo.size.height)
                    .clipped()
                    .saturation(DesignTokens.isMono ? 0 : 1)
                    // 性能封顶 35（旧 100% = 全屏 60）
                    .blur(radius: min(
                        store.blurPercent * 0.35, 35))
                    .scaleEffect(
                        1 + store.blurPercent / 100 * 0.12)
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
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(DesignTokens.ink)
            preview
            HStack(spacing: 10) {
                Button("从相册选择") { showPicker = true }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(DesignTokens.primaryInk)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(DesignTokens.primaryFill,
                                in: Capsule())
                Button("恢复默认") {
                    store.reset()
                    status = "已恢复默认底布"
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(DesignTokens.ink)
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(DesignTokens.cardStrong,
                            in: Capsule())
                .overlay(Capsule().stroke(
                    DesignTokens.glassStroke,
                    lineWidth: DesignTokens.glassStrokeWidth))
                .disabled(!store.hasImage
                          && store.blurPercent
                              == UI2WallpaperStore.defaultBlur
                          && store.dimPercent
                              == UI2WallpaperStore.defaultDim)
                .opacity(store.hasImage ? 1 : 0.55)
            }
            .buttonStyle(.plain)
            sliderRow("壁纸模糊", value: store.blurPercent) {
                store.setBlurPercent($0)
            }
            sliderRow("壁纸压暗", value: store.dimPercent) {
                store.setDimPercent($0)
            }
            Text(status
                 ?? "选图后画布与玻璃背景同步生效，重启保留。")
                .font(.system(size: 12))
                .foregroundStyle(DesignTokens.inkSecondary)
        }
        .photosPicker(isPresented: $showPicker,
                      selection: $photoItem,
                      matching: .images)
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task {
                let data = try? await item.loadTransferable(
                    type: Data.self)
                if let data, store.importImage(data: data) {
                    status = "壁纸已应用到画布"
                } else {
                    status = "这张图读不出来，换一张试试"
                }
                photoItem = nil
            }
        }
    }

    private var preview: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(DesignTokens.cardStrong)
            if let image = store.image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity)
                    .frame(height: 110)
                    .clipped()
                    .saturation(DesignTokens.isMono ? 0 : 1)
                    .blur(radius: store.blurPercent * 0.25)
                    .scaleEffect(
                        1 + store.blurPercent / 100 * 0.12)
                    .overlay(Color.black.opacity(
                        store.dimPercent / 100 * 0.85))
            } else {
                Text("未设置壁纸，画布为封面环境光底布")
                    .font(.system(size: 12))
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
        set: @escaping (Double) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(DesignTokens.ink)
                Spacer()
                Text("\(Int(value.rounded()))%")
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(DesignTokens.inkSecondary)
            }
            Slider(value: Binding(get: { value }, set: set),
                   in: 0...100, step: 1)
                .tint(DesignTokens.accent)
                .disabled(!store.hasImage)
        }
        .opacity(store.hasImage ? 1 : 0.55)
    }
}
