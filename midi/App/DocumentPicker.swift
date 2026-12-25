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
    /// 当前已呈现的选择器（弱引用，系统持有）：
    /// 上一个还没关又来新请求时先关旧的再呈现，
    /// 旧版直接在旧选择器上叠新选择器，两个
    /// delegate 回调都进 finish()，先关的那个会把
    /// 新请求的回调以旧文件/取消误结。
    private weak var activePicker:
        UIDocumentPickerViewController?
    private var attempts = 0
    /// 请求代次：看门狗/重试闭包只认自己那一代，新请求不会被
    /// 旧看门狗误杀、旧重试不会串话到新请求。
    private var requestGeneration = 0

    func present(types: [UTType], allowsMultiple: Bool,
                 asCopy: Bool = true,
                 completion: @escaping (Result<[URL], Error>) -> Void) {
        // 上一次还没结束就又请求：先以取消收尾旧的，防回调丢失/串话
        if let old = self.completion {
            self.completion = nil
            old(.failure(CocoaError(.userCancelled)))
        }
        self.completion = completion
        attempts = 0
        requestGeneration += 1
        let generation = requestGeneration
        if let active = activePicker,
           active.presentingViewController != nil {
            // 旧选择器还挂在屏幕上：先关掉，消失完成
            // 后再呈现新的，绝不叠两层选择器串回调。
            activePicker = nil
            active.dismiss(animated: false) { [weak self] in
                MainActor.assumeIsolated {
                    self?.tryPresent(
                        types: types,
                        allowsMultiple: allowsMultiple,
                        asCopy: asCopy, generation: generation)
                }
            }
            return
        }
        tryPresent(types: types, allowsMultiple: allowsMultiple,
                   asCopy: asCopy, generation: generation)
    }

    private func tryPresent(types: [UTType], allowsMultiple: Bool,
                            asCopy: Bool, generation: Int) {
        guard completion != nil, generation == requestGeneration
        else { return }
        attempts += 1
        guard let top = Self.topViewController() else {
            if attempts < 20 {
                retry(types: types, allowsMultiple: allowsMultiple,
                      asCopy: asCopy, generation: generation)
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
                retry(types: types, allowsMultiple: allowsMultiple,
                      asCopy: asCopy, generation: generation)
                return
            }
        }
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: types, asCopy: asCopy)
        picker.allowsMultipleSelection = allowsMultiple
        picker.shouldShowFileExtensions = true
        picker.delegate = self
        activePicker = picker
        DispatchQueue.main.async { [weak top] in
            top?.present(picker, animated: true)
        }
        // 呈现看门狗：present 被系统吞掉时 delegate 永不回调，
        // 旧版 completion 就此卡死、后续导入全没反应。0.8 秒后
        // 选择器不在窗口层级且回调未结 -> 明确失败收尾。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self, weak picker] in
            guard let self, generation == self.requestGeneration,
                  self.completion != nil,
                  picker?.view.window == nil,
                  picker?.presentingViewController == nil else { return }
            if self.activePicker === picker {
                self.activePicker = nil
            }
            self.finish(.failure(NSError(
                domain: "DocumentPicker", code: 2,
                userInfo: [NSLocalizedDescriptionKey:
                    "文件选择器未能打开，请再点一次导入"])))
        }
    }

    private func retry(types: [UTType], allowsMultiple: Bool,
                       asCopy: Bool, generation: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.tryPresent(types: types,
                             allowsMultiple: allowsMultiple,
                             asCopy: asCopy,
                             generation: generation)
        }
    }

    private func finish(_ result: Result<[URL], Error>) {
        let callback = completion
        completion = nil
        requestGeneration += 1 // 作废本代看门狗/重试
        // 回调延迟到选择器消失动画之后：delegate 回调时选择器
        // 还在 dismiss，此时立刻弹 Alert/开窗会被系统吞掉且
        // 绑定状态卡死，表现为「选了文件没导入也没提示」。
        // 取消无后续 UI，立即回调。
        if case .failure(let error) = result,
           (error as NSError).code == NSUserCancelledError {
            callback?(result)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            callback?(result)
        }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController,
                        didPickDocumentsAt urls: [URL]) {
        // 只认当前选择器：被新请求顶掉的旧选择器
        // 迟到回调不得误结新请求。
        guard controller === activePicker else { return }
        activePicker = nil
        finish(.success(urls))
    }

    func documentPickerWasCancelled(
        _ controller: UIDocumentPickerViewController) {
        guard controller === activePicker else { return }
        activePicker = nil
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
        // 正在消失的菜单/dialog 不能当 presenter（present
        // 被系统吞、菜单项像点不动）：退回其呈现者。
        while let current = top, current.isBeingDismissed {
            top = current.presentingViewController
        }
        return top
    }
}
