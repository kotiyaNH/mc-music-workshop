import Compression
import Foundation

/// zip 读写（stored / raw deflate）+ CRC32，无第三方库。
/// deflate/inflate 用系统 Compression（raw DEFLATE, RFC 1951）。
enum WCZip {

    struct Entry {
        var name: String
        var data: Data
    }

    // MARK: CRC32（IEEE）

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
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }

    // MARK: raw deflate / inflate

    static func deflateRaw(_ data: Data) -> Data? {
        if data.isEmpty { return Data([0x03, 0x00]) }
        let capacity = data.count + 64
        var dst = [UInt8](repeating: 0, count: capacity)
        let written: Int = data.withUnsafeBytes { srcRaw in
            guard let src = srcRaw.bindMemory(to: UInt8.self)
                .baseAddress else { return 0 }
            return compression_encode_buffer(
                &dst, capacity, src, data.count, nil, COMPRESSION_ZLIB)
        }
        guard written > 0 else { return nil }
        return Data(dst[0..<written])
    }

    static let maxInflatedBytes = 128 * 1024 * 1024

    /// 解压：expectedSize 已知时精确分配并验长；
    /// 未知时倍增试探，全程封顶，压缩比异常拒绝（防 zip 炸弹）。
    static func inflateRaw(_ data: Data,
                           expectedSize: Int? = nil) throws -> Data {
        if data.isEmpty {
            if let expectedSize, expectedSize != 0 {
                throw WCError("deflate 解压长度不一致")
            }
            return Data()
        }
        if let expectedSize {
            guard expectedSize >= 0,
                  expectedSize <= maxInflatedBytes else {
                throw WCError("deflate 解压数据过大")
            }
            if expectedSize == 0 {
                throw WCError("deflate 解压长度不一致")
            }
        }
        var capacity = expectedSize
            ?? min(maxInflatedBytes, max(65_536, data.count * 4))
        while true {
            var dst = [UInt8](repeating: 0, count: capacity)
            let written: Int = data.withUnsafeBytes { srcRaw in
                guard let src = srcRaw.bindMemory(to: UInt8.self)
                    .baseAddress else { return 0 }
                return compression_decode_buffer(
                    &dst, capacity, src, data.count, nil,
                    COMPRESSION_ZLIB)
            }
            guard written > 0 else {
                throw WCError("deflate 解压失败")
            }
            if let expected = expectedSize {
                guard written == expected else {
                    throw WCError("deflate 解压长度不一致")
                }
                return Data(dst[0..<written])
            }
            if written < capacity {
                if written > 1024 * 1024, written > data.count * 200 {
                    throw WCError("deflate 压缩比异常，疑似解压炸弹")
                }
                return Data(dst[0..<written])
            }
            guard capacity < maxInflatedBytes else {
                throw WCError("deflate 解压数据过大")
            }
            capacity = min(maxInflatedBytes, capacity * 2)
        }
    }

    // MARK: 写 zip（DOS 时间固定 1980-01-01，可复现）

    static func append16(_ v: UInt16, to data: inout Data) {
        data.append(UInt8(v & 0xFF))
        data.append(UInt8((v >> 8) & 0xFF))
    }

    static func append32(_ v: UInt32, to data: inout Data) {
        for i in 0..<4 {
            data.append(UInt8((v >> UInt32(8 * i)) & 0xFF))
        }
    }

    /// 写 zip：能压则 method 8 否则 stored。
    /// 超 zip32 表示范围直接抛错，不静默丢条目。
    static func write(entries: [Entry]) throws -> Data {
        guard entries.count < 0xFFFF else {
            throw WCError("zip 条目数超过上限")
        }
        var out = Data()
        var central = Data()
        let dosDate: UInt16 = (0 << 9) | (1 << 5) | 1
        for entry in entries {
            let nameBytes = [UInt8](entry.name.utf8)
            guard nameBytes.count <= 0xFFFF,
                  entry.data.count <= Int(UInt32.max),
                  out.count <= Int(UInt32.max) else {
                throw WCError("zip 条目名或大小超出 zip32 上限")
            }
            let crc = crc32(entry.data)
            var method: UInt16 = 0
            var payload = entry.data
            if !entry.data.isEmpty,
               let comp = deflateRaw(entry.data),
               comp.count < entry.data.count {
                method = 8
                payload = comp
            }
            let localOffset = UInt32(out.count)
            append32(0x0403_4B50, to: &out)
            append16(20, to: &out)
            append16(0x0800, to: &out)
            append16(method, to: &out)
            append16(0, to: &out)
            append16(dosDate, to: &out)
            append32(crc, to: &out)
            append32(UInt32(payload.count), to: &out)
            append32(UInt32(entry.data.count), to: &out)
            append16(UInt16(nameBytes.count), to: &out)
            append16(0, to: &out)
            out.append(contentsOf: nameBytes)
            out.append(payload)

            append32(0x0201_4B50, to: &central)
            append16(20, to: &central)
            append16(20, to: &central)
            append16(0x0800, to: &central)
            append16(method, to: &central)
            append16(0, to: &central)
            append16(dosDate, to: &central)
            append32(crc, to: &central)
            append32(UInt32(payload.count), to: &central)
            append32(UInt32(entry.data.count), to: &central)
            append16(UInt16(nameBytes.count), to: &central)
            append16(0, to: &central)
            append16(0, to: &central)
            append16(0, to: &central)
            append16(0, to: &central)
            append32(0, to: &central)
            append32(localOffset, to: &central)
            central.append(contentsOf: nameBytes)
        }
        guard out.count <= Int(UInt32.max),
              central.count <= Int(UInt32.max) else {
            throw WCError("zip 超过 4GB，不支持 zip64")
        }
        let centralOffset = UInt32(out.count)
        out.append(central)
        append32(0x0605_4B50, to: &out)
        append16(0, to: &out)
        append16(0, to: &out)
        append16(UInt16(entries.count), to: &out)
        append16(UInt16(entries.count), to: &out)
        append32(UInt32(central.count), to: &out)
        append32(centralOffset, to: &out)
        append16(0, to: &out)
        return out
    }
}

/// zip 中央目录流式读取器：只读目录定位条目，
/// 内容按需解压（带上限与 CRC 校验），未改条目可原样拷贝载荷。
/// 注入/探测/回校验共用。原文件只读。
final class WCZipReader {
    struct Meta {
        var name: String
        var nameBytes: [UInt8]
        var method: Int
        var flags: Int
        var crc: UInt32
        var compSize: Int
        var rawSize: Int
        var externalAttrs: UInt32
        var dataOffset: UInt64
    }

    let url: URL
    let fileSize: UInt64
    private(set) var entries: [Meta] = []
    private let handle: FileHandle

    init(url: URL) throws {
        self.url = url
        handle = try FileHandle(forReadingFrom: url)
        fileSize = try handle.seekToEnd()
        do {
            try parseCentralDirectory()
        } catch {
            try? handle.close()
            throw error
        }
    }

    func close() {
        try? handle.close()
    }

    func meta(named name: String) -> Meta? {
        entries.first { $0.name == name }
    }

    func readExact(at offset: UInt64, count: Int) throws -> Data {
        try handle.seek(toOffset: offset)
        var data = Data()
        data.reserveCapacity(count)
        while data.count < count {
            guard let chunk = try handle.read(
                upToCount: count - data.count), !chunk.isEmpty else {
                throw WCError("zip 数据越界")
            }
            data.append(chunk)
        }
        return data
    }

    /// 解压单个条目：先按元数据拦截大小，加密条目拒绝，
    /// 解压后验长度与 CRC。
    func entryData(_ meta: Meta, maxBytes: Int) throws -> Data {
        guard meta.flags & 0x2001 == 0 else {
            throw WCError("存档条目 \(meta.name) 已加密，无法注入")
        }
        guard meta.rawSize <= maxBytes,
              meta.compSize <= maxBytes + maxBytes / 8 + 65_536 else {
            throw WCError(
                "存档条目 \(meta.name) 太大"
                    + "（\(meta.rawSize / 1024 / 1024)MB），无法注入")
        }
        let payload = try readExact(at: meta.dataOffset,
                                    count: meta.compSize)
        let data: Data
        switch meta.method {
        case 0:
            data = payload
        case 8:
            data = try WCZip.inflateRaw(payload,
                                        expectedSize: meta.rawSize)
        default:
            throw WCError("zip 压缩方法不支持（\(meta.method)）")
        }
        guard data.count == meta.rawSize,
              WCZip.crc32(data) == meta.crc else {
            throw WCError(
                "存档条目 \(meta.name) 校验失败（CRC 不一致），"
                    + "存档可能已损坏，已拒绝注入")
        }
        return data
    }

    private func parseCentralDirectory() throws {
        guard fileSize >= 22 else {
            throw WCError("不是 zip 文件（太小）")
        }
        let tailCount = Int(min(fileSize, 22 + 65_536))
        let tail = [UInt8](try readExact(
            at: fileSize - UInt64(tailCount), count: tailCount))
        func u16(_ bytes: [UInt8], _ off: Int) -> Int {
            Int(bytes[off]) | (Int(bytes[off + 1]) << 8)
        }
        func u32(_ bytes: [UInt8], _ off: Int) -> Int {
            Int(bytes[off]) | (Int(bytes[off + 1]) << 8)
                | (Int(bytes[off + 2]) << 16)
                | (Int(bytes[off + 3]) << 24)
        }
        var eocd = -1
        var scan = tail.count - 22
        while scan >= 0 {
            if u32(tail, scan) == 0x0605_4B50,
               scan + 22 + u16(tail, scan + 20) == tail.count {
                eocd = scan
                break
            }
            scan -= 1
        }
        guard eocd >= 0 else {
            throw WCError("不是 zip 文件（找不到目录）")
        }
        guard u16(tail, eocd + 4) == 0, u16(tail, eocd + 6) == 0 else {
            throw WCError("不支持多卷 zip 存档")
        }
        let total = u16(tail, eocd + 10)
        let centralSize = u32(tail, eocd + 12)
        let centralOffset = u32(tail, eocd + 16)
        guard centralSize != 0xFFFF_FFFF,
              centralOffset != 0xFFFF_FFFF,
              UInt64(centralOffset) + UInt64(centralSize) <= fileSize
        else { throw WCError("不支持 zip64 存档") }
        let central = [UInt8](try readExact(
            at: UInt64(centralOffset), count: centralSize))
        var parsed: [Meta] = []
        parsed.reserveCapacity(total)
        var pos = 0
        var seenNames = Set<String>()
        for _ in 0..<total {
            guard pos + 46 <= central.count,
                  u32(central, pos) == 0x0201_4B50 else {
                throw WCError("zip 中央目录损坏")
            }
            let flags = u16(central, pos + 8)
            let method = u16(central, pos + 10)
            let crc = UInt32(bitPattern: Int32(
                truncatingIfNeeded: u32(central, pos + 16)))
            let compSize = u32(central, pos + 20)
            let rawSize = u32(central, pos + 24)
            let nameLen = u16(central, pos + 28)
            let extraLen = u16(central, pos + 30)
            let commentLen = u16(central, pos + 32)
            let externalAttrs = UInt32(bitPattern: Int32(
                truncatingIfNeeded: u32(central, pos + 38)))
            let localOffset = u32(central, pos + 42)
            guard compSize != 0xFFFF_FFFF, rawSize != 0xFFFF_FFFF,
                  localOffset != 0xFFFF_FFFF else {
                throw WCError("不支持 zip64 存档")
            }
            let nameStart = pos + 46
            guard nameStart + nameLen + extraLen + commentLen
                    <= central.count else {
                throw WCError("zip 中央目录损坏")
            }
            let nameBytes = Array(
                central[nameStart..<(nameStart + nameLen)])
            let name = String(decoding: nameBytes, as: UTF8.self)
            pos = nameStart + nameLen + extraLen + commentLen
            if name.hasSuffix("/") { continue }
            // 条目名穿越/绝对路径不传播到输出（Zip Slip）；
            // 重复条目拒绝（同安卓口径，游戏取哪条不确定）。
            let normalized = name.replacingOccurrences(of: "\\",
                                                       with: "/")
            guard !normalized.hasPrefix("/"),
                  !normalized.split(separator: "/")
                      .contains("..") else {
                throw WCError("存档含不合法条目名 \(name)，已拒绝注入")
            }
            guard seenNames.insert(name).inserted else {
                throw WCError("存档含重复条目 \(name)，已拒绝注入")
            }
            let local = [UInt8](try readExact(
                at: UInt64(localOffset), count: 30))
            guard u32(local, 0) == 0x0403_4B50 else {
                throw WCError("zip 本地头损坏")
            }
            let dataOffset = UInt64(localOffset) + 30
                + UInt64(u16(local, 26)) + UInt64(u16(local, 28))
            guard dataOffset + UInt64(compSize) <= fileSize else {
                throw WCError("zip 数据越界")
            }
            parsed.append(Meta(
                name: name, nameBytes: nameBytes, method: method,
                flags: flags, crc: crc, compSize: compSize,
                rawSize: rawSize, externalAttrs: externalAttrs,
                dataOffset: dataOffset))
        }
        entries = parsed
    }
}
