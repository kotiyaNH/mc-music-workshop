import SwiftUI

// MARK: - 曲库筛选 / 排序 / 视图模式

/// 曲库筛选胶囊：全部 / 收藏 / 最近（最近按最近播放序）。
/// 收藏态与 UIState.libraryFavoritesOnly 双向同步，
/// 开始菜单磁贴点开曲库仍直接落到收藏。
enum LibraryFilter: String, CaseIterable, Identifiable {
    case all, favorites, recent
    var id: String { rawValue }
    var label: String {
        switch self {
        case .all: return "全部"
        case .favorites: return "收藏"
        case .recent: return "最近"
        }
    }
}

/// 排序：最近添加（曲库扫描序 = 文件修改时间降序）/ 名称 / 时长（短→长）。
enum LibrarySort: String, CaseIterable, Identifiable {
    case added, name, duration
    var id: String { rawValue }
    var label: String {
        switch self {
        case .added: return "最近添加"
        case .name: return "名称"
        case .duration: return "时长"
        }
    }
}

/// 封面墙 / 列表双模式：墙为默认，列表承接 swipeActions
/// （SwiftUI 滑动操作只在 List 行上可用，网格格子没有）。
enum LibraryViewMode: String {
    case wall, list
}

// MARK: - 哈希名识别与别名（只存本机，不改文件）

enum LibraryNaming {
    private static let aliasKey = "librarySongAliases"

    /// 哈希长名：去掉 -/_ 后 ≥16 位且全为十六进制字符
    /// （如同步/导出工具生成的 a1b2c3… 文件名），
    /// 正常曲名含空格/中文/其它字母不会误判。
    static func isHashName(_ title: String) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        // 空标题（如 ".mid" 文件）同安卓显示「未命名曲目 N」
        if trimmed.isEmpty { return true }
        guard trimmed.allSatisfy({
            $0.isHexDigit || $0 == "-" || $0 == "_"
        }) else { return false }
        let core = trimmed.filter { $0.isHexDigit }
        return core.count >= 16
    }

    /// 哈希名曲目的「未命名曲目 N」编号：按曲目 id 排序赋值，
    /// 新导入哈希曲不会让已有编号漂移。
    static func unnamedNumbers(songs: [Song]) -> [String: Int] {
        let hashed = songs.filter { isHashName($0.title) }
            .sorted { $0.id < $1.id }
        var result: [String: Int] = [:]
        for (index, song) in hashed.enumerated() {
            result[song.id] = index + 1
        }
        return result
    }

    /// 显示名优先级：用户别名 > 未命名曲目 N（哈希名）> 原文件名。
    static func displayTitle(song: Song, aliases: [String: String],
                             unnamed: [String: Int]) -> String {
        if let alias = aliases[song.id],
           !alias.trimmingCharacters(in: .whitespaces).isEmpty {
            return alias
        }
        if let number = unnamed[song.id] {
            return "未命名曲目 \(number)"
        }
        return song.title
    }

    static func loadAliases() -> [String: String] {
        UserDefaults.standard.dictionary(forKey: aliasKey)
            as? [String: String] ?? [:]
    }

    static func saveAliases(_ aliases: [String: String]) {
        UserDefaults.standard.set(aliases, forKey: aliasKey)
    }
}

// MARK: - 确定性随机（封面/波形按曲目 id 哈希生成，跨启动稳定）

struct LibrarySeededRNG: RandomNumberGenerator {
    private var state: UInt64

    init(seedString: String) {
        // FNV-1a 64：不用 Swift Hasher（每进程随机种子，封面会变脸）
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in seedString.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x0000_0100_0000_01b3
        }
        state = hash == 0 ? 0x9e37_79b9_7f4a_7c15 : hash
    }

    mutating func next() -> UInt64 {
        // xorshift64*
        state ^= state >> 12
        state ^= state << 25
        state ^= state >> 27
        return state &* 0x2545_f491_4f6c_dd1d
    }
}

// MARK: - 封面（钢琴卷帘式色块：黑白灰 + 一色莫奈淡彩）

struct SongCoverView: View {
    let songID: String
    let pal: Palette
    var cornerRadius: CGFloat = 14

    /// 莫奈淡彩（每曲只取一色）：深色版 / 浅色版成对，
    /// 浅色底上略加深保对比，仍是淡彩不抢黑白灰主体。
    private static let monetPastels: [(dark: Int, light: Int)] = [
        (0xB8A9C9, 0x9B87B8), // 淡紫
        (0xA3B8CC, 0x7E9DBD), // 雾蓝
        (0xD9B8C4, 0xC48FA5), // 淡粉
        (0xA8BFA5, 0x7FA37B), // 鼠尾草
        (0xD9C9A3, 0xBFA873), // 奶油黄
        (0xA3C4BC, 0x74A89C), // 淡青
    ]

    private func pastel(seed: UInt64) -> Color {
        let pair = Self.monetPastels[
            Int(seed % UInt64(Self.monetPastels.count))]
        let value = pal.isDark ? pair.dark : pair.light
        return Color(red: Double((value >> 16) & 0xFF) / 255,
                     green: Double((value >> 8) & 0xFF) / 255,
                     blue: Double(value & 0xFF) / 255)
    }

    var body: some View {
        Canvas { context, size in
            // 底色与列表/墙面同源（panelAlt），无黑底断层
            context.fill(Path(CGRect(origin: .zero, size: size)),
                         with: .color(pal.panelAlt))
            let lanes = 10
            let laneHeight = size.height / CGFloat(lanes)
            // 卷帘横格（音高行）+ 竖格（小节）
            var grid = Path()
            for lane in 1..<lanes {
                let y = laneHeight * CGFloat(lane)
                grid.move(to: CGPoint(x: 0, y: y))
                grid.addLine(to: CGPoint(x: size.width, y: y))
            }
            for beat in 1..<4 {
                let x = size.width * CGFloat(beat) / 4
                grid.move(to: CGPoint(x: x, y: 0))
                grid.addLine(to: CGPoint(x: x, y: size.height))
            }
            context.stroke(grid, with: .color(pal.grid), lineWidth: 1)
            // 音符色块：约三成莫奈淡彩，其余黑白灰阶
            var rng = LibrarySeededRNG(seedString: songID)
            let accent = pastel(seed: rng.next())
            let greys = [pal.faint, pal.secondary, pal.accent]
            let noteCount = 20 + Int.random(in: 0...8, using: &rng)
            for _ in 0..<noteCount {
                let lane = Int.random(in: 0..<lanes, using: &rng)
                let widthRatio = Double.random(in: 0.07...0.26,
                                               using: &rng)
                let xRatio = Double.random(
                    in: 0...(1 - widthRatio), using: &rng)
                let height = laneHeight * 0.58
                let rect = CGRect(
                    x: size.width * CGFloat(xRatio),
                    y: laneHeight * CGFloat(lane)
                        + (laneHeight - height) / 2,
                    width: size.width * CGFloat(widthRatio),
                    height: height)
                let usePastel = Double.random(in: 0...1, using: &rng)
                    < 0.32
                let color = usePastel
                    ? accent.opacity(pal.isDark ? 0.9 : 0.85)
                    : greys[Int.random(in: 0..<greys.count,
                                       using: &rng)]
                        .opacity(Double.random(in: 0.45...0.9,
                                               using: &rng))
                context.fill(
                    Path(roundedRect: rect,
                         cornerRadius: min(3, height / 2)),
                    with: .color(color))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius,
                                    style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: cornerRadius,
                                  style: .continuous)
            .stroke(pal.border, lineWidth: 1))
        .accessibilityHidden(true)
    }
}

// MARK: - 波形（继续播放卡：已播段近白/近黑，未播段灰）

struct SongWaveformView: View {
    let songID: String
    /// 0...1 断点/当前进度
    let progress: Double
    let pal: Palette

    var body: some View {
        Canvas { context, size in
            var rng = LibrarySeededRNG(seedString: songID + "#wave")
            let bars = 44
            let gap: CGFloat = 2
            let barWidth = max(
                1, (size.width - gap * CGFloat(bars - 1))
                    / CGFloat(bars))
            let played = min(1, max(0, progress))
            for index in 0..<bars {
                let ratio = Double(index) / Double(bars - 1)
                // 中段隆起的包络 + 随机抖动，像一段真实波形
                let envelope = 0.45 + 0.55 * sin(ratio * .pi)
                let heightRatio = min(
                    1, envelope
                        * Double.random(in: 0.35...1, using: &rng))
                let height = max(3, size.height * CGFloat(heightRatio))
                let rect = CGRect(
                    x: CGFloat(index) * (barWidth + gap),
                    y: (size.height - height) / 2,
                    width: barWidth, height: height)
                let isPlayed = ratio <= played && played > 0
                context.fill(
                    Path(roundedRect: rect, cornerRadius: barWidth / 2),
                    with: .color(isPlayed
                                 ? pal.accent
                                 : pal.faint.opacity(0.45)))
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - 继续播放卡（最近一首 + 断点进度，点按播放/暂停）

struct ContinuePlayingCard: View {
    let song: Song
    let displayTitle: String
    let progress: Double
    let timeText: String
    let isPlaying: Bool
    let pal: Palette
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                SongCoverView(songID: song.id, pal: pal,
                              cornerRadius: 12)
                    .frame(width: 54, height: 54)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        // 绿只作状态点：播放中才亮
                        if isPlaying {
                            Circle().fill(pal.green)
                                .frame(width: 6, height: 6)
                        }
                        Text(isPlaying ? "正在播放" : "继续播放")
                            .font(.system(size: 10, weight: .semibold))
                            .tracking(1.5)
                            .foregroundStyle(pal.faint)
                    }
                    Text(displayTitle)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(pal.text)
                        .keyText(minScale: 0.85)
                    SongWaveformView(songID: song.id,
                                     progress: progress, pal: pal)
                        .frame(height: 22)
                    Text(timeText)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(pal.secondary)
                        .keyText()
                }
                Spacer(minLength: 0)
                Image(systemName: isPlaying
                      ? "pause.fill" : "play.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(pal.onAccent)
                    .frame(width: 40, height: 40)
                    .background(pal.accent, in: Circle())
                    .contentTransition(.symbolEffect(.replace))
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(pal.cardFill,
                        in: RoundedRectangle(cornerRadius: 18,
                                             style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18,
                                      style: .continuous)
                .stroke(LinearGradient(
                    colors: [pal.glassHighlight, .clear],
                    startPoint: .top, endPoint: .bottom),
                    lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 18,
                                           style: .continuous))
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(
            "\(isPlaying ? "暂停" : "继续播放") \(displayTitle)，\(timeText)")
    }
}

// MARK: - 筛选胶囊（选中白底黑字，浅色反转为黑底白字）

struct LibraryFilterCapsule: View {
    let title: String
    let selected: Bool
    let pal: Palette
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12,
                              weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? pal.onAccent : pal.text)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(height: 32)
                .background(selected ? pal.accent : pal.glassFill,
                            in: Capsule())
                .overlay(Capsule().stroke(
                    selected ? pal.borderStrong : pal.border,
                    lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - 底部搜索胶囊（搜索沉底）

struct LibrarySearchCapsule: View {
    @Binding var text: String
    let pal: Palette

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(pal.faint)
            TextField("搜索曲目", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .foregroundStyle(pal.text)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(pal.faint)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 42)
        .background(pal.barGlass, in: Capsule())
        .overlay(Capsule().stroke(pal.border, lineWidth: 1))
        .shadow(color: Color.black.opacity(pal.isDark ? 0.35 : 0.12),
                radius: 10, y: 3)
    }
}
