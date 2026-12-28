import SwiftUI

// MARK: - 界面配置（单页版）
//
// iOS 单页化后桌面图标/小部件/多窗口已删除，只保留仍在用的
// 配置：模块隐藏、背景模糊、优雅动画。旧存档多余字段
// （shortcuts/showIcons/showWidget）解码时忽略，不锁死。
// 设置页永不允许隐藏（恢复入口防锁死）。

struct DesktopConfig: Codable {
    /// 被隐藏的内置模块 kind rawValue 集合
    var hiddenKinds: [String] = []
    /// 窗口模糊强度（%）0~100，默认 25（用户定版）；
    /// 0 = 静态深底无环境光
    var blurPercent: Double = 25
    /// 优雅动画开关（关 = 极光背景静止）
    var elegantMotion: Bool = true
}

extension DesktopConfig {
    private enum CodingKeys: String, CodingKey {
        case hiddenKinds, blurPercent, elegantMotion
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hiddenKinds = ((try? c.decodeIfPresent(
            [String].self, forKey: .hiddenKinds)) ?? nil) ?? []
        blurPercent = ((try? c.decodeIfPresent(Double.self,
                        forKey: .blurPercent)) ?? nil) ?? 25
        elegantMotion = ((try? c.decodeIfPresent(Bool.self,
                          forKey: .elegantMotion)) ?? nil) ?? true
    }
}

@MainActor
final class DesktopStore: ObservableObject {
    static let shared = DesktopStore()
    @Published private(set) var config: DesktopConfig {
        didSet { if !suppressSave { save() } }
    }
    /// 滑杆拖动中只更新内存、松手再落盘（同安卓
    /// setBlurPercent(persist:)）：旧版每步都 JSON
    /// 编码+写 UserDefaults，拖一趟写几十次。
    private var suppressSave = false
    private let key = "desktopConfigV1"

    init() {
        if let data = UserDefaults.standard.data(forKey: key) {
            if let decoded = try? JSONDecoder().decode(
                DesktopConfig.self, from: data) {
                config = Self.sanitized(decoded)
            } else {
                // 损坏先备份 .bak（不覆盖旧备份）再写默认
                CorruptDataBackup.backup(key: key, data: data)
                config = DesktopConfig()
                save()
            }
        } else {
            config = DesktopConfig()
        }
    }

    private static func sanitized(_ c: DesktopConfig) -> DesktopConfig {
        var c = c
        c.hiddenKinds = Array(Set(c.hiddenKinds.filter {
            $0 != WindowKind.settings.rawValue
                && WindowKind(rawValue: $0) != nil
        })).sorted()
        c.blurPercent = min(100, max(0,
            c.blurPercent.isFinite ? c.blurPercent : 25))
        return c
    }

    private func save() {
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    func isHidden(_ kind: WindowKind) -> Bool {
        config.hiddenKinds.contains(kind.rawValue)
    }

    /// 隐藏内置模块（可恢复）；设置拒绝隐藏防锁死。
    func setHidden(_ kind: WindowKind, hidden: Bool) {
        guard kind != .settings else { return }
        var kinds = Set(config.hiddenKinds)
        if hidden { kinds.insert(kind.rawValue) }
        else { kinds.remove(kind.rawValue) }
        let sorted = Array(kinds).sorted()
        if sorted != config.hiddenKinds {
            config.hiddenKinds = sorted
        }
    }

    func setBlurPercent(_ v: Double, persist: Bool = true) {
        // NaN 入 config 会毒化整份持久化
        guard v.isFinite else { return }
        suppressSave = !persist
        config.blurPercent = min(100, max(0, v))
        suppressSave = false
        if persist { save() }
    }
    func setElegantMotion(_ v: Bool) { config.elegantMotion = v }
}
