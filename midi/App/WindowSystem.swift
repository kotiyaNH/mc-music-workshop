import SwiftUI

/// 单页功能页：走带 / 音轨 / 钢琴卷帘 / 五线谱 / 混音台 / 曲库 / 音色 / 设置 / MC 工坊
/// iOS 单页化后多窗口系统已删除，此枚举只作页面标识。
enum WindowKind: String, CaseIterable, Codable, Identifiable {
    case transport, project, roll, score, mixer, library, soundFont, settings, workshop
    var id: String { rawValue }
    var title: String {
        switch self {
        case .transport: return "走带"
        case .project: return "音轨"
        case .roll: return "钢琴卷帘"
        case .score: return "五线谱"
        case .mixer: return "混音台"
        case .library: return "曲库"
        case .soundFont: return "音色"
        case .settings: return "设置"
        case .workshop: return "MC 工坊"
        }
    }
    var icon: String {
        switch self {
        case .transport: return "play.rectangle"
        case .project: return "square.stack.3d.up"
        case .roll: return "pianokeys"
        case .score: return "music.note.list"
        case .mixer: return "slider.vertical.3"
        case .library: return "folder"
        case .soundFont: return "waveform"
        case .settings: return "gearshape"
        case .workshop: return "cube.box"
        }
    }
}
