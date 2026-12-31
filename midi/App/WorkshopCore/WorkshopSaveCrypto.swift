import Foundation

/// 存档加密状态（导出/注入的输出口径）。
/// decrypted = 解密明文（现行默认，导出字节与无此功能时一致）；
/// encrypted = 网易加密（db 数据库文件加魔数头 + XOR）。
/// 结构文件 .mcstructure 不含存档数据库，此选择不适用。
enum WCSaveEncryption: String, CaseIterable, Identifiable, Sendable {
    case decrypted
    case encrypted

    var id: String { rawValue }

    var label: String {
        self == .decrypted ? "解密明文" : "网易加密"
    }

    var icon: String {
        self == .decrypted ? "lock.open" : "lock"
    }

    var detail: String {
        switch self {
        case .decrypted:
            return "不加密，国际版能直接打开。"
        case .encrypted:
            return "按网易格式加密，国际版打不开。"
        }
    }
}

/// 网易存档 LevelDB 加解密，口径复用 save-decrypt 的
/// DecryptEngine：文件头 4 字节魔数 0x801D3001，正文用
/// 8 字节密钥循环 XOR，默认密钥 ASCII "88329851"；
/// 自定义密钥由 CURRENT 已知明文 "MANIFEST" 反推。
/// 加密范围仅 db 直接子文件 CURRENT / MANIFEST-* /
/// *.ldb / *.sst，LOCK 与 *.log 不加密、不解密。
/// 旧魔数 0x901D3001（旧版 AES）明确报错，不静默处理。
enum WCSaveCrypto {

    static let magic: [UInt8] = [0x80, 0x1D, 0x30, 0x01]
    static let oldMagic: [UInt8] = [0x90, 0x1D, 0x30, 0x01]
    static let defaultKey: [UInt8] = Array("88329851".utf8)
    /// CURRENT 正常只有几十字节，超 64KB 必然异常，
    /// 反推密钥前先拦（与 save-decrypt 一致）。
    static let maxCurrentSize = 64 * 1024

    static var oldEncryptionError: WCError {
        WCError("检测到旧版加密（AES，魔数 0x901D3001），"
            + "这种存档目前无法解密/注入，已拒绝处理。")
    }

    // MARK: - 范围 / 识别

    /// MANIFEST-<数字> 才算 LevelDB 的 MANIFEST 名。
    static func isManifestName(_ name: String) -> Bool {
        let lower = name.lowercased()
        guard lower.hasPrefix("manifest-") else { return false }
        let digits = lower.dropFirst("manifest-".count)
        return !digits.isEmpty && digits.unicodeScalars.allSatisfy {
            $0.value >= 0x30 && $0.value <= 0x39
        }
    }

    /// db 直接子文件名是否在加解密范围内：
    /// CURRENT / MANIFEST-* / *.ldb / *.sst。
    /// LOCK、*.log、presets.json 等不在范围内，原样保留。
    static func isTransformableDbFile(_ directName: String) -> Bool {
        let lower = directName.lowercased()
        return lower == "current"
            || isManifestName(directName)
            || (lower.hasSuffix(".ldb") && lower.count > 4)
            || (lower.hasSuffix(".sst") && lower.count > 4)
    }

    /// 条目名是否在 dbPrefix 直接子层且在加解密范围内。
    static func isTransformableEntry(
        _ entryName: String, dbPrefix: String
    ) -> Bool {
        guard entryName.hasPrefix(dbPrefix) else { return false }
        let direct = String(entryName.dropFirst(dbPrefix.count))
        guard !direct.isEmpty, !direct.contains("/") else {
            return false
        }
        return isTransformableDbFile(direct)
    }

    static func isEncrypted(_ data: Data) -> Bool {
        data.count >= magic.count
            && Array(data.prefix(magic.count)) == magic
    }

    static func isOldEncrypted(_ data: Data) -> Bool {
        data.count >= oldMagic.count
            && Array(data.prefix(oldMagic.count)) == oldMagic
    }

    // MARK: - 变换

    private static func xorInPlace(
        _ data: inout Data, key: [UInt8]
    ) {
        guard !key.isEmpty, !data.isEmpty else { return }
        data.withUnsafeMutableBytes { buffer in
            guard let base = buffer
                .bindMemory(to: UInt8.self).baseAddress
            else { return }
            for index in 0..<buffer.count {
                base[index] ^= key[index % key.count]
            }
        }
    }

    static func xor(_ data: Data, key: [UInt8]) -> Data {
        var result = Data(data)
        xorInPlace(&result, key: key)
        return result
    }

    /// 明文 -> 网易加密（魔数头 + XOR）。调用方须确知
    /// 输入是明文（自生成数据或已判明文），不做魔数猜测。
    static func encrypt(_ plain: Data, key: [UInt8]) -> Data {
        var out = Data(magic)
        out.append(xor(plain, key: key))
        return out
    }

    /// 网易加密 -> 明文；无魔数头返回 nil（本就是明文）。
    static func decrypt(_ data: Data, key: [UInt8]) -> Data? {
        guard isEncrypted(data) else { return nil }
        return xor(data.dropFirst(magic.count), key: key)
    }

    /// 把输入条目对齐到目标状态：范围内文件逐个按自身
    /// 魔数判断（混合状态逐文件对齐，与 save-decrypt
    /// 解密只处理加密文件一致），范围外原样返回。
    /// 旧魔数明确报错。
    static func transform(
        _ data: Data, entryName: String, dbPrefix: String,
        to target: WCSaveEncryption, key: [UInt8]
    ) throws -> Data {
        guard isTransformableEntry(entryName, dbPrefix: dbPrefix)
        else { return data }
        if isOldEncrypted(data) { throw oldEncryptionError }
        switch target {
        case .encrypted:
            return isEncrypted(data)
                ? data : encrypt(data, key: key)
        case .decrypted:
            return decrypt(data, key: key) ?? data
        }
    }

    /// 自生成明文按目标状态变换（世界导出/新表/新 MANIFEST）：
    /// 明文确知，加密时直接加头，不按魔数猜测跳过。
    static func applyToPlain(
        _ plain: Data, target: WCSaveEncryption, key: [UInt8]
    ) -> Data {
        target == .encrypted ? encrypt(plain, key: key) : plain
    }

    // MARK: - 密钥解析

    /// 由加密的 CURRENT 解析密钥：默认密钥能解出
    /// 全文是合法 MANIFEST-<数字> 就用默认；否则用已知
    /// 明文 "MANIFEST" 反推 8 字节自定义密钥，反推结果
    /// 必须让 CURRENT 全文合法才可信（正文不足 9 字节
    /// 不可反推，明确报错）。
    /// CURRENT 全文校验：恰好 MANIFEST-<数字> 加可选单个
    /// 换行（\n 或 \r\n），全串锚定；合法返回所指名。
    /// 与安卓 SaveCrypto.validatedManifestName 同口径。
    static func validatedManifestName(
        _ plainCurrent: Data
    ) -> String? {
        guard let text = String(
            data: plainCurrent, encoding: .utf8),
            Array(text.utf8) == Array(plainCurrent)
        else { return nil }
        var body = text
        if body.hasSuffix("\r\n") {
            body = String(body.dropLast(2))
        } else if body.hasSuffix("\n") {
            body = String(body.dropLast())
        }
        guard body.hasPrefix("MANIFEST-"),
              isManifestName(body) else { return nil }
        return body
    }

    static func resolveKey(encryptedCurrent: Data) throws -> [UInt8] {
        guard isEncrypted(encryptedCurrent) else {
            throw WCError("存档 CURRENT 未加密，无法解析加密密钥")
        }
        let payload = encryptedCurrent.dropFirst(magic.count)
        let plain = xor(payload, key: defaultKey)
        if validatedManifestName(plain) != nil {
            return defaultKey
        }
        guard payload.count >= 9 else {
            throw WCError("无法识别这个存档的加密密钥，"
                + "可能不是网易版存档，或格式已更新。")
        }
        let known = Array("MANIFEST".utf8)
        let derived = zip(payload.prefix(8), known).map { $0 ^ $1 }
        let check = xor(payload, key: derived)
        guard validatedManifestName(check) != nil else {
            throw WCError("无法识别这个存档的加密密钥，"
                + "可能不是网易版存档，或格式已更新。")
        }
        return derived
    }

    // MARK: - 输入识别

    /// 输入存档识别结果：状态 + 密钥（加密时非 nil）
    /// + CURRENT 明文（供读 MANIFEST 名，免重复解压）。
    struct Detection: Sendable {
        var state: WCSaveEncryption
        var key: [UInt8]?
        var currentPlain: Data
    }

    /// 按 db/CURRENT 自动识别输入加密状态并解析密钥。
    /// CURRENT 缺失/过大/旧魔数/密钥不可识别均明确报错。
    static func detect(
        reader: WCZipReader, dbPrefix: String
    ) throws -> Detection {
        guard let currentMeta = reader.meta(
            named: dbPrefix + "CURRENT") else {
            throw WCError("存档里找不到 db/CURRENT，不是世界存档")
        }
        guard currentMeta.rawSize <= maxCurrentSize else {
            throw WCError("db/CURRENT 文件异常过大（超过 64KB），"
                + "存档可能已损坏，无法可靠处理。")
        }
        let current = try reader.entryData(
            currentMeta, maxBytes: maxCurrentSize)
        if isOldEncrypted(current) { throw oldEncryptionError }
        guard isEncrypted(current) else {
            return Detection(state: .decrypted, key: nil,
                             currentPlain: current)
        }
        let key = try resolveKey(encryptedCurrent: current)
        // resolveKey 已验 "MANIFEST-" 前缀，解密必成功
        let plain = decrypt(current, key: key) ?? Data()
        return Detection(state: .encrypted, key: key,
                         currentPlain: plain)
    }

    /// 读范围内条目并解密到明文（MANIFEST/表文件用）：
    /// 加密则用 key 解（key 为 nil 说明与 CURRENT 状态
    /// 不一致，明确报错），明文原样，旧魔数报错。
    /// LevelDB 表文件明文校验：尾部 8 字节魔数
    /// 0xDB4775248B80FB57（小端）。隔壁幻想市
    /// extract_commands.py 同口径断言此魔数。
    static func isLevelDbTablePlain(_ data: Data) -> Bool {
        let footer: [UInt8] = [0x57, 0xFB, 0x80, 0x8B,
                               0x24, 0x75, 0x47, 0xDB]
        return data.count >= 48
            && Array(data.suffix(8)) == footer
    }

    /// 读范围内条目并解密到明文。混合状态（CURRENT
    /// 明文、表/MANIFEST 已加密）不再直接判死：先用
    /// 网易默认密钥试解，调用方 validate 验过（MANIFEST
    /// 可解析 / 表尾魔数）才采信，验不过仍明确报错，
    /// 绝不拿猜的明文继续。无 validate 时不猜。
    static func plainData(
        _ data: Data, entryLabel: String, key: [UInt8]?,
        validate: ((Data) -> Bool)? = nil
    ) throws -> Data {
        if isOldEncrypted(data) { throw oldEncryptionError }
        guard isEncrypted(data) else { return data }
        if let key {
            return decrypt(data, key: key) ?? data
        }
        if let validate,
           let trial = decrypt(data, key: defaultKey),
           validate(trial) {
            return trial
        }
        throw WCError("存档加密状态不一致：\(entryLabel) 已加密"
            + "但 db/CURRENT 是明文，且默认密钥试解未通过"
            + "校验，无法可靠处理，请先用解密工具统一后再试。")
    }

    /// 回执/探测的加密状态明示文案。
    static func stateNote(
        input: WCSaveEncryption?, output: WCSaveEncryption
    ) -> String {
        switch (input, output) {
        case (.encrypted, .decrypted):
            return "输入存档为网易加密，已自动解密读取；"
                + "输出为解密明文"
        case (.encrypted, .encrypted):
            return "输入存档为网易加密，输出保持网易加密"
                + "（沿用输入密钥）"
        case (.decrypted, .encrypted):
            return "输入存档为解密明文，输出已加密为网易格式"
                + "（默认密钥）"
        case (.decrypted, .decrypted):
            return "输出为解密明文"
        case (nil, .encrypted):
            return "输出为网易加密（默认密钥，"
                + "db 数据库已加密，LOCK/.log 不加密）"
        case (nil, .decrypted):
            return "输出为解密明文"
        }
    }
}
