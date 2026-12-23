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

    /// 解压输出硬上限：LevelDb 单块/条目远小于此，超限按损坏处理，
    /// 防 zip 炸弹先分配后报错（旧版未知大小可分配约 1GB）。
    static let maxInflatedBytes = 128 * 1024 * 1024

    /// raw deflate 解压。expectedSize 已知时精确分配，否则倍增试探，
    /// 全程不超过 maxInflatedBytes，压缩比异常（>200:1 且 >1MB）亦拒绝。
    static func inflateRaw(_ data: Data, expectedSize: Int? = nil) throws -> Data {
        if data.isEmpty { return Data() }
        if let expectedSize {
            guard expectedSize >= 0,
                  expectedSize <= Self.maxInflatedBytes else {
                throw EngineError("deflate 解压数据过大")
            }
        }
        var capacity = expectedSize
            ?? min(Self.maxInflatedBytes, max(65536, data.count * 4))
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
                if written > 1024 * 1024, written > data.count * 200 {
                    throw EngineError("deflate 压缩比异常，疑似解压炸弹")
                }
                return Data(dst[0..<written])
            }
            // 恰好填满可能被截断，扩容重试（硬上限防爆，不超分配）
            guard capacity < Self.maxInflatedBytes else {
                throw EngineError("deflate 解压数据过大")
            }
            capacity = min(Self.maxInflatedBytes, capacity * 2)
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

        // 超 zip32 表示范围的条目跳过而非 UInt 转换 trap 崩溃
        let entries = Array(entries.prefix(0xFFFF)).filter {
            $0.name.utf8.count <= 0xFFFF
                && $0.data.count <= Int(UInt32.max)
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
        append16(UInt16(clamping: entries.count), to: &out)
        append16(UInt16(clamping: entries.count), to: &out)
        append32(UInt32(central.count), to: &out)
        append32(centralOffset, to: &out)
        append16(0, to: &out)                       // comment len
        return out
    }

}
