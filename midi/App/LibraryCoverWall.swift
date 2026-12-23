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

/// 排序（与安卓 LibrarySort 一致）：导入时间（曲库扫描序
/// = 文件修改时间降序）/ 名称 / 时长（长→短）/ 音符数（多→少）。
enum LibrarySort: String, CaseIterable, Identifiable {
    case added, name, duration, notes
    var id: String { rawValue }
    var label: String {
        switch self {
        case .added: return "导入时间"
        case .name: return "名称"
        case .duration: return "时长"
        case .notes: return "音符数"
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

    /// 哈希长名（与安卓 isHashLikeTitle 逐项一致）：长十六
    /// 进制（≥16 且含数字+字母）、UUID、纯数字时间戳
    /// （≥10 位）、长 base64 式令牌（≥24 位且大小写+数字
    /// 俱全）。含中文/非 ASCII 或空格的一律视为真名，
    /// 不误伤正常曲名。旧 iOS 只认十六进制，时间戳与
    /// 令牌名在两端显示不一致。
    static func isHashName(_ title: String) -> Bool {
        let t = title.trimmingCharacters(in: .whitespaces)
        // 空标题（如 ".mid" 文件）同安卓显示「未命名曲目 N」
        if t.isEmpty { return true }
        if t.contains(where: { !$0.isASCII }) { return false }
        if t.contains(" ") { return false }
        // UUID：8-4-4-4-12 十六进制
        let parts = t.split(separator: "-",
                            omittingEmptySubsequences: false)
        if parts.count == 5,
           zip(parts, [8, 4, 4, 4, 12]).allSatisfy({
               $0.count == $1 && $0.allSatisfy(\.isHexDigit)
           }) {
            return true
        }
        if t.allSatisfy(\.isHexDigit), t.count >= 16,
           t.contains(where: \.isNumber),
           t.contains(where: \.isLetter) {
            return true
        }
        if t.allSatisfy(\.isNumber), t.count >= 10 { return true }
        return t.count >= 24
            && t.allSatisfy {
                $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_"
            }
            && t.contains(where: \.isNumber)
            && t.contains(where: \.isUppercase)
            && t.contains(where: \.isLowercase)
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
            // 中性灰渐变底（同安卓 LibraryCoverArt）：深色
            // #232329→#121216、浅色 #F4F4F7→#DEDEE4，
            // 明暗随 id 微变，封面墙不整片同底
            var seedRng = LibrarySeededRNG(seedString: songID)
            let shade = Double(seedRng.next() & 0xFF) / 255
            let top = pal.isDark
                ? Color(red: 0x1B / 255, green: 0x24 / 255,
                        blue: 0x3D / 255)
                    .opacity(0.85 + shade * 0.15)
                : Color(red: 0xF4 / 255, green: 0xF4 / 255,
                        blue: 0xF7 / 255)
            let bottom = pal.isDark
                ? Color(red: 0x12 / 255, green: 0x12 / 255,
                        blue: 0x16 / 255)
                : Color(red: 0xDE / 255, green: 0xDE / 255,
                        blue: 0xE4 / 255)
            context.fill(
                Path(CGRect(origin: .zero, size: size)),
                with: .linearGradient(
                    Gradient(colors: [top, bottom]),
                    startPoint: .zero,
                    endPoint: CGPoint(x: 0, y: size.height)))
            // 环境色晕染：本曲淡彩大半径径向光压在底上，
            // 封面与极光背景同色系融合，不再黑块割裂
            // （学 SoundOne 封面模糊作环境色，参数自定）
            let tint = pastel(seed: seedRng.next())
            let tintCenter = CGPoint(x: size.width * 0.78,
                                     y: size.height * 0.10)
            let tintRadius = max(size.width, size.height) * 0.95
            context.fill(
                Path(ellipseIn: CGRect(
                    x: tintCenter.x - tintRadius,
                    y: tintCenter.y - tintRadius,
                    width: tintRadius * 2,
                    height: tintRadius * 2)),
                with: .radialGradient(
                    Gradient(colors: [
                        tint.opacity(pal.isDark ? 0.42 : 0.30),
                        .clear]),
                    center: tintCenter, startRadius: 0,
                    endRadius: tintRadius))
            let tint2Center = CGPoint(x: size.width * 0.08,
                                      y: size.height * 0.95)
            context.fill(
                Path(ellipseIn: CGRect(
                    x: tint2Center.x - tintRadius,
                    y: tint2Center.y - tintRadius,
                    width: tintRadius * 2,
                    height: tintRadius * 2)),
                with: .radialGradient(
                    Gradient(colors: [
                        tint.opacity(pal.isDark ? 0.26 : 0.18),
                        .clear]),
                    center: tint2Center, startRadius: 0,
                    endRadius: tintRadius))
            let lanes = 9 // 同安卓 9 行卷帘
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
            // 音符色块：约三成莫奈淡彩（逐块取色，同安卓
            // 多色混排；旧 iOS 整曲单色，墙面发单调），
            // 其余黑白灰阶
            var rng = LibrarySeededRNG(seedString: songID)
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
                    ? pastel(seed: rng.next())
                        .opacity(pal.isDark ? 0.9 : 0.85)
                    : greys[Int.random(in: 0..<greys.count,
                                       using: &rng)]
                        .opacity(Double.random(in: 0.45...0.9,
                                               using: &rng))
                context.fill(
                    Path(roundedRect: rect,
                         cornerRadius: min(3, height / 2)),
                    with: .color(color))
            }
            // 底部压暗（同安卓）：时长/播放徽标压在封面上
            // 也读得清，深 0.22 / 浅 0.10，55% 高度起渐入
            context.fill(
                Path(CGRect(origin: .zero, size: size)),
                with: .linearGradient(
                    Gradient(colors: [
                        .clear,
                        Color.black.opacity(
                            pal.isDark ? 0.22 : 0.10),
                    ]),
                    startPoint: CGPoint(
                        x: 0, y: size.height * 0.55),
                    endPoint: CGPoint(x: 0, y: size.height)))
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
            let bars = 36 // 同安卓 LibraryWaveform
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
    var eyebrow: String? = nil
    var height: CGFloat = 300
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .bottomLeading) {
                SongCoverView(songID: song.id, pal: pal,
                              cornerRadius: 28)
                    .frame(height: height)
                LinearGradient(
                    colors: [.clear, .black.opacity(0.55)],
                    startPoint: .center, endPoint: .bottom)
                    .clipShape(RoundedRectangle(
                        cornerRadius: 28, style: .continuous))
                VStack(alignment: .leading, spacing: 5) {
                    Text(eyebrow ?? (isPlaying
                         ? "继续播放 · 播放中" : "继续播放"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                    Text(displayTitle)
                        .font(.system(size: 30, weight: .heavy))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                    HStack(spacing: 6) {
                        Text("MIDI")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(.white.opacity(0.25),
                                        in: RoundedRectangle(
                                            cornerRadius: 6))
                        Text(timeText)
                            .font(.system(size: 12,
                                          design: .monospaced))
                            .foregroundStyle(.white.opacity(0.85))
                            .keyText()
                    }
                    SongWaveformView(songID: song.id,
                                     progress: progress, pal: pal)
                        .frame(height: 26)
                }
                .padding(18)
                .padding(.trailing, 76)
                VStack {
                    Spacer()
                    Image(systemName: isPlaying
                          ? "pause.fill" : "play.fill")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(.black)
                        .frame(width: 56, height: 56)
                        .background(.white, in: Circle())
                        .shadow(color: .black.opacity(0.35),
                                radius: 10, y: 4)
                        .contentTransition(.symbolEffect(.replace))
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(18)
            }
            .overlay(RoundedRectangle(cornerRadius: 28,
                                      style: .continuous)
                .stroke(Color.white.opacity(0.24), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 28,
                                           style: .continuous))
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(
            "\(isPlaying ? "暂停" : "继续播放") \(displayTitle)，\(timeText)")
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
        // 审计：补 material——液态玻璃三层（ultraThin
        // 模糊封面墙 + barGlass 底 + glassEffect 边缘），
        // 搜索字不压在封面色块上
        .nativeGlassCapsule(dark: pal.isDark)
    }
}
