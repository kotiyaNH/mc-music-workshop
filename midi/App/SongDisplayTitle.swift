import Foundation

/// 全 App 统一曲目显示名（消灭 SHA-256 哈希串直显）：
/// 1. 用户自定义名（别名）；
/// 2. 去掉哈希前缀后的原始文件名（如「<64位哈希>_夜曲」
///    →「夜曲」）；
/// 3. 纯哈希名 →「未命名曲目 N」，编号与曲库完全一致
///    （LibraryNaming.unnamedNumbers 按 id 排序赋值）；
/// 4. 其余原文件名。
/// 无曲库上下文时（displayTitle 属性）纯哈希名退回无编号
/// 「未命名曲目」，也绝不露哈希串；有曲库处一律用
/// displayTitle(in:) 拿到与曲库一致的编号。
enum SongTitleFormatter {
    static func title(for song: Song, in songs: [Song]) -> String {
        title(for: song,
              aliases: LibraryNaming.loadAliases(),
              unnamed: LibraryNaming.unnamedNumbers(songs: songs))
    }

    /// 已有别名/编号快照时走此重载，避免列表/排序逐行重算。
    static func title(for song: Song,
                      aliases: [String: String],
                      unnamed: [String: Int]) -> String {
        if let alias = aliases[song.id]?
            .trimmingCharacters(in: .whitespaces),
           !alias.isEmpty {
            return alias
        }
        let raw = song.title
            .trimmingCharacters(in: .whitespaces)
        if let stripped = strippingHashPrefix(raw) {
            return stripped
        }
        if LibraryNaming.isHashName(raw) {
            if let number = unnamed[song.id] {
                return "未命名曲目 \(number)"
            }
            return "未命名曲目"
        }
        return raw
    }

    /// 剥离「哈希前缀 + 分隔符」：长十六进制（≥16）、
    /// UUID、纯数字时间戳（≥10 位）后跟 -/_/空格/·，
    /// 且剩余部分非空、本身不是哈希名时才剥，避免误伤
    /// 正常曲名（如「2024-夜曲」数字段不足 10 位不剥）。
    static func strippingHashPrefix(_ raw: String) -> String? {
        // UUID 前缀内部含连字符，先整段判定再剥
        if raw.count > 37 {
            let head = String(raw.prefix(36))
            let parts = head.split(separator: "-",
                                   omittingEmptySubsequences: false)
            let sep = raw[raw.index(raw.startIndex, offsetBy: 36)]
            if parts.count == 5,
               zip(parts, [8, 4, 4, 4, 12]).allSatisfy({
                   $0.count == $1 && $0.allSatisfy(\.isHexDigit)
               }),
               ["-", "_", " ", "·", "."].contains(sep) {
                let rest = String(raw.dropFirst(37))
                    .trimmingCharacters(in: CharacterSet(
                        charactersIn: "-_ ·."))
                if !rest.isEmpty,
                   !LibraryNaming.isHashName(rest) {
                    return rest
                }
            }
        }
        let separators: Set<Character> = ["-", "_", " ", "·", "."]
        guard let cut = raw.firstIndex(where: {
            separators.contains($0)
        }) else { return nil }
        let prefix = String(raw[..<cut])
        let rest = String(raw[raw.index(after: cut)...])
            .trimmingCharacters(in: CharacterSet(
                charactersIn: "-_ ·."))
        guard !rest.isEmpty,
              !LibraryNaming.isHashName(rest),
              isHashPrefix(prefix) else { return nil }
        return rest
    }

    private static func isHashPrefix(_ prefix: String) -> Bool {
        if prefix.count >= 16,
           prefix.allSatisfy(\.isHexDigit),
           prefix.contains(where: \.isNumber),
           prefix.contains(where: \.isLetter) {
            return true
        }
        if prefix.count >= 10,
           prefix.allSatisfy(\.isNumber) {
            return true
        }
        return false
    }
}

extension Song {
    /// 无曲库上下文的显示名兜底：别名 > 去哈希前缀原名
    /// > 未命名曲目（无编号）> 原名，永不露哈希串。
    var displayTitle: String {
        SongTitleFormatter.title(for: self, in: [])
    }

    /// 有曲库上下文：纯哈希名带与曲库一致的编号 N。
    /// 曲库/播放页/搜索/工坊/中控台统一走此入口。
    func displayTitle(in songs: [Song]) -> String {
        SongTitleFormatter.title(for: self, in: songs)
    }
}

// MARK: - 哈希名识别与别名（自 LibraryCoverWall 提取，旧封面墙已删）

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
