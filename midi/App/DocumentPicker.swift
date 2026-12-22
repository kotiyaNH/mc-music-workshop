import UIKit
import UniformTypeIdentifiers

/// UIKit 文档选择器（治本替代 SwiftUI .fileImporter）：
/// - 侧载/自签名环境下 .fileImporter 会静默不呈现，UIDocumentPicker 不受影响；
/// - 从 Menu 触发时菜单控制器尚在消失，SwiftUI 呈现会被吞，这里等
///   顶层控制器稳定后再呈现，失败明确回调，不静默；
/// - asCopy: true 拿到沙盒内副本，无需安全作用域权限维护。
@MainActor
final class DocumentPicker: NSObject, UIDocumentPickerDelegate {
    static let shared = DocumentPicker()

    private var completion: ((Result<[URL], Error>) -> Void)?
    private var attempts = 0

    func present(types: [UTType], allowsMultiple: Bool,
                 completion: @escaping (Result<[URL], Error>) -> Void) {
        // 上一次还没结束就又请求：先以取消收尾旧的，防回调丢失/串话
        if let old = self.completion {
            self.completion = nil
            old(.failure(CocoaError(.userCancelled)))
        }
        self.completion = completion
        attempts = 0
        tryPresent(types: types, allowsMultiple: allowsMultiple)
    }

    private func tryPresent(types: [UTType], allowsMultiple: Bool) {
        guard completion != nil else { return }
        attempts += 1
        guard let top = Self.topViewController() else {
            if attempts < 20 {
                retry(types: types, allowsMultiple: allowsMultiple)
            } else {
                finish(.failure(NSError(
                    domain: "DocumentPicker", code: 1,
                    userInfo: [NSLocalizedDescriptionKey:
                        "找不到可呈现文件选择器的窗口，请重试"])))
            }
            return
        }
        // 菜单/sheet 正在消失或呈现动画中时 present 会被系统吞掉，
        // 等它稳定（上限约 2 秒）再呈现。
        if top.isBeingDismissed || top.isBeingPresented
            || top.transitionCoordinator != nil {
            if attempts < 40 {
                retry(types: types, allowsMultiple: allowsMultiple)
                return
            }
        }
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: types, asCopy: true)
        picker.allowsMultipleSelection = allowsMultiple
        picker.shouldShowFileExtensions = true
        picker.delegate = self
        top.present(picker, animated: true)
    }

    private func retry(types: [UTType], allowsMultiple: Bool) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.tryPresent(types: types, allowsMultiple: allowsMultiple)
        }
    }

    private func finish(_ result: Result<[URL], Error>) {
        let callback = completion
        completion = nil
        callback?(result)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController,
                        didPickDocumentsAt urls: [URL]) {
        finish(.success(urls))
    }

    func documentPickerWasCancelled(
        _ controller: UIDocumentPickerViewController) {
        finish(.failure(CocoaError(.userCancelled)))
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive }
            ?? scenes.first
        var top = scene?.windows.first { $0.isKeyWindow }?.rootViewController
            ?? scene?.windows.first?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
}
