import Foundation
import Compression

/// 无第三方库的 zip 读写（stored / raw deflate）+ CRC32。
/// deflate/inflate 用系统 Compression 框架（COMPRESSION_ZLIB 为 raw DEFLATE，
/// RFC 1951，无 zlib 头尾），与安卓 java.util.zip Deflater(1, nowrap=true) 同格式。
enum ZipArchive {

    struct Entry {
        var name: String
        var data: Data
    }

    // MARK: - CRC32（zip 用，IEEE 多项式）

    private static let crcTable: [UInt32] = {
        (0..<256).map { i -> UInt32 in
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
            }
            return c
        }
    }()

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFFFFFF
    }

    // MARK: - raw deflate / inflate

    /// raw deflate 压缩；失败返回 nil（调用方回退 stored）。
    static func deflateRaw(_ data: Data) -> Data? {
        if data.isEmpty { return Data([0x03, 0x00]) } // 空块
        let capacity = data.count + 64
        var dst = [UInt8](repeating: 0, count: capacity)
        let written: Int = data.withUnsafeBytes { srcRaw in
            guard let src = srcRaw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return compression_encode_buffer(
                &dst, capacity, src, data.count, nil, COMPRESSION_ZLIB
            )
        }
        guard written > 0 else { return nil }
        return Data(dst[0..<written])
    }

    /// raw deflate 解压。expectedSize 已知时精确分配，否则倍增试探。
    static func inflateRaw(_ data: Data, expectedSize: Int? = nil) throws -> Data {
        if data.isEmpty { return Data() }
        var capacity = expectedSize ?? max(65536, data.count * 4)
        while true {
            var dst = [UInt8](repeating: 0, count: capacity)
            let written: Int = data.withUnsafeBytes { srcRaw in
                guard let src = srcRaw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(
                    &dst, capacity, src, data.count, nil, COMPRESSION_ZLIB
                )
            }
            if written == 0 {
                throw EngineError("deflate 解压失败")
            }
            if let expected = expectedSize {
                guard written == expected else {
                    throw EngineError("deflate 解压长度不一致")
                }
                return Data(dst[0..<written])
            }
            if written < capacity {
                return Data(dst[0..<written])
            }
            // 恰好填满可能被截断，扩容重试（上限防爆）
            guard capacity < 512 * 1024 * 1024 else {
                throw EngineError("deflate 解压数据过大")
            }
            capacity *= 2
        }
    }

    // MARK: - 写 zip

    /// 写 zip：能压则 method 8，否则 stored（与安卓 ZipOutputStream level 1 口径接近）。
    static func write(entries: [Entry]) -> Data {
        var out = Data()
        var central = Data()
        // DOS 时间固定 1980-01-01，保证可复现
        let dosTime: UInt16 = 0
        let dosDate: UInt16 = (0 << 9) | (1 << 5) | 1

        func append16(_ v: UInt16, to data: inout Data) {
            data.append(UInt8(v & 0xFF))
            data.append(UInt8((v >> 8) & 0xFF))
        }
        func append32(_ v: UInt32, to data: inout Data) {
            for i in 0..<4 { data.append(UInt8((v >> UInt32(8 * i)) & 0xFF)) }
        }

        for entry in entries {
            let nameBytes = [UInt8](entry.name.utf8)
            let crc = crc32(entry.data)
            var method: UInt16 = 0
            var payload = entry.data
            if !entry.data.isEmpty, let comp = deflateRaw(entry.data),
               comp.count < entry.data.count {
                method = 8
                payload = comp
            }
            let localOffset = UInt32(out.count)
            append32(0x04034B50, to: &out)          // local header signature
            append16(20, to: &out)                  // version needed
            append16(0x0800, to: &out)              // UTF-8 文件名标志
            append16(method, to: &out)
            append16(dosTime, to: &out)
            append16(dosDate, to: &out)
            append32(crc, to: &out)
            append32(UInt32(payload.count), to: &out)
            append32(UInt32(entry.data.count), to: &out)
            append16(UInt16(nameBytes.count), to: &out)
            append16(0, to: &out)                   // extra len
            out.append(contentsOf: nameBytes)
            out.append(payload)

            append32(0x02014B50, to: &central)      // central header signature
            append16(20, to: &central)              // version made by
            append16(20, to: &central)              // version needed
            append16(0x0800, to: &central)
            append16(method, to: &central)
            append16(dosTime, to: &central)
            append16(dosDate, to: &central)
            append32(crc, to: &central)
            append32(UInt32(payload.count), to: &central)
            append32(UInt32(entry.data.count), to: &central)
            append16(UInt16(nameBytes.count), to: &central)
            append16(0, to: &central)               // extra
            append16(0, to: &central)               // comment
            append16(0, to: &central)               // disk
            append16(0, to: &central)               // internal attrs
            append32(0, to: &central)               // external attrs
            append32(localOffset, to: &central)
            central.append(contentsOf: nameBytes)
        }

        let centralOffset = UInt32(out.count)
        out.append(central)
        append32(0x06054B50, to: &out)              // EOCD
        append16(0, to: &out)
        append16(0, to: &out)
        append16(UInt16(entries.count), to: &out)
        append16(UInt16(entries.count), to: &out)
        append32(UInt32(central.count), to: &out)
        append32(centralOffset, to: &out)
        append16(0, to: &out)                       // comment len
        return out
    }

    // MARK: - 读 zip

    /// 读 zip 全部文件条目（保序，跳过目录）。支持 stored/deflate 与 data descriptor。
    static func read(_ data: Data) throws -> [Entry] {
        let bytes = [UInt8](data)
        guard bytes.count >= 22 else { throw EngineError("不是 zip 文件（太小）") }
        func u16(_ off: Int) -> Int {
            Int(bytes[off]) | (Int(bytes[off + 1]) << 8)
        }
        func u32(_ off: Int) -> Int {
            Int(bytes[off]) | (Int(bytes[off + 1]) << 8) |
                (Int(bytes[off + 2]) << 16) | (Int(bytes[off + 3]) << 24)
        }
        // 从尾部找 EOCD
        var eocd = -1
        var i = bytes.count - 22
        while i >= 0 {
            if u32(i) == 0x06054B50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw EngineError("不是 zip 文件（找不到目录）") }
        let total = u16(eocd + 10)
        var pos = u32(eocd + 16)
        var entries: [Entry] = []
        for _ in 0..<total {
            guard pos + 46 <= bytes.count, u32(pos) == 0x02014B50 else {
                throw EngineError("zip 中央目录损坏")
            }
            let method = u16(pos + 10)
            let compSize = u32(pos + 20)
            let rawSize = u32(pos + 24)
            let nameLen = u16(pos + 28)
            let extraLen = u16(pos + 30)
            let commentLen = u16(pos + 32)
            let localOffset = u32(pos + 42)
            guard compSize != 0xFFFFFFFF, rawSize != 0xFFFFFFFF,
                  localOffset != 0xFFFFFFFF else {
                throw EngineError("不支持 zip64 存档")
            }
            let nameStart = pos + 46
            guard nameStart + nameLen <= bytes.count else {
                throw EngineError("zip 中央目录损坏")
            }
            let name = String(decoding: bytes[nameStart..<(nameStart + nameLen)],
                              as: UTF8.self)
            pos = nameStart + nameLen + extraLen + commentLen
            if name.hasSuffix("/") { continue }
            // 本地头定位数据
            guard localOffset + 30 <= bytes.count,
                  u32(localOffset) == 0x04034B50 else {
                throw EngineError("zip 本地头损坏")
            }
            let localNameLen = u16(localOffset + 26)
            let localExtraLen = u16(localOffset + 28)
            let dataStart = localOffset + 30 + localNameLen + localExtraLen
            guard dataStart + compSize <= bytes.count else {
                throw EngineError("zip 数据越界")
            }
            let payload = Data(bytes[dataStart..<(dataStart + compSize)])
            let content: Data
            switch method {
            case 0:
                content = payload
            case 8:
                content = try inflateRaw(payload, expectedSize: rawSize)
            default:
                throw EngineError("zip 压缩方法不支持（\(method)）")
            }
            entries.append(Entry(name: name, data: content))
        }
        return entries
    }
}
