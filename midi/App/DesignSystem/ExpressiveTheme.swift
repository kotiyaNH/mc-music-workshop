import SwiftUI
import ExpressiveUI

// MARK: - Expressive 主题（27.8.51 build150）
// kotiya 确认接入 edenkollcinaku/ExpressiveUI
// 1.0.0-beta.1（MIT，锁死版本）。设置→外观
// 第三张卡切到 .expressive 后，全 App 组件走
// Material 3 Expressive：根部注入种子色派生
// 整套角色色 + expressive 弹簧 + 开关样式；
// 分段/搜索/滑杆/进度/按钮面在各自单源口
// （GlassComponents / 本文件包装）内切换，
// 切回莫奈/单色即恢复液态玻璃。种子色跟随
// 当前套装/自定义强调色，深浅自动派生。

/// 根主题注入：挂在 UI2RootContainer 与
/// 设置 Sheet / 编辑全屏（Sheet 不继承根
/// 环境的样式注入，须各自挂）。
struct ExpressiveThemeModifier: ViewModifier {
    @ObservedObject private var theme =
        UI2ThemeStore.shared
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        if theme.isExpressive {
            content
                .expressiveColors(ExpressiveColors(
                    seed: theme.accentColor,
                    scheme: scheme))
                .expressiveMotion(.expressive)
                // 全局开关 = Material Switch；
                // 各页 Toggle 无显式样式，统一生效
                .toggleStyle(.expressive)
                // 无显式样式的裸文字钮走 Material
                // text 钮（不抢主操作）；显式样式
                // （PressScale 等）由按钮面单源
                // liquidGlassButton 切 Material 面
                .buttonStyle(.expressive(.text))
        } else {
            content
        }
    }
}

extension View {
    func expressiveTheme() -> some View {
        modifier(ExpressiveThemeModifier())
    }
}

/// 滑杆单源包装：签名对齐 SwiftUI Slider
/// 常用形，Expressive 模式换 ExpressiveSlider
/// （16pt 轨 + 4×44 竖条柄），其余原样。
struct AdaptiveSlider: View {
    @Binding private var value: Double
    private let bounds: ClosedRange<Double>
    private let step: Double?
    private let onEditingChanged: (Bool) -> Void
    @ObservedObject private var theme =
        UI2ThemeStore.shared

    init(value: Binding<Double>,
         in bounds: ClosedRange<Double> = 0...1,
         step: Double? = nil,
         onEditingChanged: @escaping (Bool) -> Void
            = { _ in }) {
        _value = value
        self.bounds = bounds
        self.step = step
        self.onEditingChanged = onEditingChanged
    }

    var body: some View {
        if theme.isExpressive {
            if let step {
                ExpressiveSlider(
                    value: $value, in: bounds,
                    step: step,
                    onEditingChanged: onEditingChanged)
            } else {
                ExpressiveSlider(
                    value: $value, in: bounds,
                    onEditingChanged: onEditingChanged)
            }
        } else if let step {
            Slider(value: $value, in: bounds,
                   step: step,
                   onEditingChanged: onEditingChanged)
        } else {
            Slider(value: $value, in: bounds,
                   onEditingChanged: onEditingChanged)
        }
    }
}

/// 进度单源包装：定值走 wavy 线性进度，
/// 不定走 LoadingIndicator 形变转圈。
struct AdaptiveProgressView: View {
    private let value: Double?
    private let total: Double
    @ObservedObject private var theme =
        UI2ThemeStore.shared

    init() { value = nil; total = 1 }
    init(value: Double, total: Double = 1) {
        self.value = value
        self.total = total
    }

    var body: some View {
        if theme.isExpressive {
            if let value {
                ExpressiveLinearWavyProgressIndicator(
                    progress: total > 0
                        ? value / total : 0)
            } else {
                ExpressiveLoadingIndicator()
            }
        } else if let value {
            ProgressView(value: value, total: total)
        } else {
            ProgressView()
        }
    }
}

/// 文本框单源包装（表单形）：Expressive
/// 模式换 filled ExpressiveTextField。
/// Alert 内 TextField 不走此口（系统弹窗
/// 只认原生字段）。
struct AdaptiveTextField: View {
    private let title: String
    @Binding private var text: String
    @ObservedObject private var theme =
        UI2ThemeStore.shared

    init(_ title: String, text: Binding<String>) {
        self.title = title
        _text = text
    }

    var body: some View {
        if theme.isExpressive {
            ExpressiveTextField(
                text: $text) {
                    Text(verbatim: title)
                }
        } else {
            TextField(title, text: $text)
        }
    }
}

// build150 retrigger: macOS runner capacity cancelled previous run
