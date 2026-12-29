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
        // 指针直读：Data 逐字节迭代在大条目上慢数倍
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            let ptr = base.assumingMemoryBound(to: UInt8.self)
            for i in 0..<rawBuf.count {
                crc = crcTable[Int((crc ^ UInt32(ptr[i])) & 0xFF)]
                    ^ (crc >> 8)
            }
        }
        return crc ^ 0xFFFF_FFFF
    }

    // MARK: raw deflate / inflate

    static func deflateRaw(_ data: Data) -> Data? {
        if data.isEmpty { return Data([0x03, 0x00]) }
        let capacity = data.count + 64
        var dst = Data(count: capacity)
        let written: Int = dst.withUnsafeMutableBytes { dstRaw in
            guard let dstPtr = dstRaw.bindMemory(to: UInt8.self)
                .baseAddress else { return 0 }
            return data.withUnsafeBytes { srcRaw in
                guard let src = srcRaw.bindMemory(to: UInt8.self)
                    .baseAddress else { return 0 }
                return compression_encode_buffer(
                    dstPtr, capacity, src, data.count, nil,
                    COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { return nil }
        dst.count = written
        return dst
    }

    static let maxInflatedBytes = 128 * 1024 * 1024

    /// 解压：expectedSize 已知时精确分配并验长；
    /// 未知时倍增试探，全程封顶，压缩比异常拒绝（防 zip 炸弹）。
    /// allowHighRatio：LevelDB 块专用——块已有 CRC 校验
    /// 与解压上限封顶，大片零数据块压缩比 legitimately
    /// 超 200（幻想市存档实测），不能按 zip 炸弹拒绝。
    static func inflateRaw(_ data: Data,
                           expectedSize: Int? = nil,
                           allowHighRatio: Bool = false,
                           maxBytes: Int = maxInflatedBytes)
        throws -> Data {
        if data.isEmpty {
            if let expectedSize, expectedSize != 0 {
                throw WCError("deflate 解压长度不一致")
            }
            return Data()
        }
        if let expectedSize {
            guard expectedSize >= 0,
                  expectedSize <= maxBytes else {
                throw WCError("deflate 解压数据过大")
            }
            if expectedSize == 0 {
                throw WCError("deflate 解压长度不一致")
            }
        }
        var capacity = expectedSize
            ?? min(maxBytes, max(65_536, data.count * 4))
        while true {
            var dst = Data(count: capacity)
            let written: Int = dst.withUnsafeMutableBytes { dstRaw in
                guard let dstPtr = dstRaw.bindMemory(to: UInt8.self)
                    .baseAddress else { return 0 }
                return data.withUnsafeBytes { srcRaw in
                    guard let src = srcRaw.bindMemory(to: UInt8.self)
                        .baseAddress else { return 0 }
                    return compression_decode_buffer(
                        dstPtr, capacity, src, data.count, nil,
                        COMPRESSION_ZLIB)
                }
            }
            guard written > 0 else {
                throw WCError("deflate 解压失败")
            }
            if let expected = expectedSize {
                guard written == expected else {
                    throw WCError("deflate 解压长度不一致")
                }
                dst.count = written
                return dst
            }
            if written < capacity {
                if !allowHighRatio, written > 1024 * 1024,
                   written > data.count * 200 {
                    throw WCError("deflate 压缩比异常，疑似解压炸弹")
                }
                dst.count = written
                return dst
            }
            guard capacity < maxBytes else {
                throw WCError("deflate 解压数据过大")
            }
            capacity = min(maxBytes, capacity * 2)
        }
    }

    /// Snappy raw 解压（Bedrock LevelDB type1 块）。
    /// 纯 Swift 实现，全程验界：声明长度封顶、offset
    /// 不越界、输出不超声明长度，损坏数据明确抛错。
    static func snappyDecompress(
        _ data: Data, maxBytes: Int
    ) throws -> Data {
        let bytes = [UInt8](data)
        var pos = 0
        var expected = 0
        var shift = 0
        while true {
            guard pos < bytes.count, shift < 35 else {
                throw WCError("Snappy 块损坏（长度前缀）")
            }
            let byte = bytes[pos]
            pos += 1
            expected |= Int(byte & 0x7F) << shift
            if byte & 0x80 == 0 { break }
            shift += 7
        }
        guard expected >= 0, expected <= maxBytes else {
            throw WCError("Snappy 解压数据过大")
        }
        var out = Data()
        out.reserveCapacity(expected)
        while pos < bytes.count {
            let tag = bytes[pos]
            pos += 1
            switch tag & 0x03 {
            case 0:
                var length = Int(tag >> 2)
                if length < 60 {
                    length += 1
                } else {
                    let extra = length - 59
                    guard pos + extra <= bytes.count else {
                        throw WCError("Snappy 块损坏（literal 长度）")
                    }
                    var value = 0
                    for i in 0..<extra {
                        value |= Int(bytes[pos + i]) << (8 * i)
                    }
                    pos += extra
                    length = value + 1
                }
                guard length > 0,
                      pos + length <= bytes.count,
                      out.count + length <= expected else {
                    throw WCError("Snappy 块损坏（literal 越界）")
                }
                out.append(contentsOf: bytes[pos..<(pos + length)])
                pos += length
            case 1, 2, 3:
                let length: Int
                let offset: Int
                switch tag & 0x03 {
                case 1:
                    length = Int((tag >> 2) & 0x07) + 4
                    guard pos < bytes.count else {
                        throw WCError("Snappy 块损坏（copy 截断）")
                    }
                    offset = (Int(tag >> 5) << 8) | Int(bytes[pos])
                    pos += 1
                case 2:
                    length = Int(tag >> 2) + 1
                    guard pos + 2 <= bytes.count else {
                        throw WCError("Snappy 块损坏（copy 截断）")
                    }
                    offset = Int(bytes[pos])
                        | (Int(bytes[pos + 1]) << 8)
                    pos += 2
                default:
                    length = Int(tag >> 2) + 1
                    guard pos + 4 <= bytes.count else {
                        throw WCError("Snappy 块损坏（copy 截断）")
                    }
                    var value = 0
                    for i in 0..<4 {
                        value |= Int(bytes[pos + i]) << (8 * i)
                    }
                    offset = value
                    pos += 4
                }
                guard offset > 0, offset <= out.count,
                      out.count + length <= expected else {
                    throw WCError("Snappy 块损坏（copy 越界）")
                }
                for _ in 0..<length {
                    out.append(out[out.endIndex - offset])
                }
            default:
                throw WCError("Snappy 块损坏（未知 tag）")
            }
        }
        guard out.count == expected else {
            throw WCError("Snappy 解压长度不一致")
        }
        return out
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
        // 预留容量：append 倍增扩容会整包反复拷贝，
        // 按原始大小估上界一次到位（压缩后只会更小）。
        var estimated = 22
        var centralEstimated = 0
        for entry in entries {
            estimated += 30 + entry.name.utf8.count
                + entry.data.count
            centralEstimated += 46 + entry.name.utf8.count
        }
        out.reserveCapacity(estimated + centralEstimated)
        central.reserveCapacity(centralEstimated)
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

extension WCZip {
    struct FileEntry {
        var name: String
        var url: URL
        /// 已是 zip 容器（.zip/.mcworld）时 stored 不重压：
        /// 内层已 deflate，再压只烧 CPU 几乎不省体积。
        var storeOnly: Bool
    }

    /// 流式写 zip 到文件：逐条目读入→压缩→落盘，峰值内存
    /// 只与单条目相关（批量导出旧版全部条目 Data + 整包
    /// Data 双驻留）。写临时件、fsync 后原子改名到目标；
    /// 返回每条目 (name, rawSize, crc) 供调用方回读核对。
    @discardableResult
    static func writeFiles(
        _ entries: [FileEntry], to destination: URL
    ) throws -> [(name: String, rawSize: Int, crc: UInt32)] {
        guard entries.count < 0xFFFF else {
            throw WCError("zip 条目数超过上限")
        }
        let parent = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: parent, withIntermediateDirectories: true)
        let temp = parent.appendingPathComponent(
            ".wc-zip-\(UUID().uuidString).tmp")
        var manifest: [(name: String, rawSize: Int, crc: UInt32)] = []
        do {
            guard FileManager.default.createFile(
                atPath: temp.path, contents: nil) else {
                throw WCError("无法创建 zip 临时文件")
            }
            let handle = try FileHandle(forWritingTo: temp)
            var central = Data()
            var offset: UInt64 = 0
            let dosDate: UInt16 = (0 << 9) | (1 << 5) | 1
            func emit(_ data: Data) throws {
                try handle.write(contentsOf: data)
                offset += UInt64(data.count)
                guard offset <= UInt64(UInt32.max) else {
                    throw WCError("zip 超过 4GB，不支持 zip64")
                }
            }
            for entry in entries {
                let data = try Data(contentsOf: entry.url)
                let nameBytes = [UInt8](entry.name.utf8)
                guard nameBytes.count <= 0xFFFF,
                      data.count <= Int(UInt32.max) else {
                    throw WCError("zip 条目名或大小超出 zip32 上限")
                }
                let crc = crc32(data)
                var method: UInt16 = 0
                var payload = data
                if !entry.storeOnly, !data.isEmpty,
                   let comp = deflateRaw(data),
                   comp.count < data.count {
                    method = 8
                    payload = comp
                }
                let localOffset = UInt32(offset)
                var local = Data()
                append32(0x0403_4B50, to: &local)
                append16(20, to: &local)
                append16(0x0800, to: &local)
                append16(method, to: &local)
                append16(0, to: &local)
                append16(dosDate, to: &local)
                append32(crc, to: &local)
                append32(UInt32(payload.count), to: &local)
                append32(UInt32(data.count), to: &local)
                append16(UInt16(nameBytes.count), to: &local)
                append16(0, to: &local)
                local.append(contentsOf: nameBytes)
                try emit(local)
                try emit(payload)

                append32(0x0201_4B50, to: &central)
                append16(20, to: &central)
                append16(20, to: &central)
                append16(0x0800, to: &central)
                append16(method, to: &central)
                append16(0, to: &central)
                append16(dosDate, to: &central)
                append32(crc, to: &central)
                append32(UInt32(payload.count), to: &central)
                append32(UInt32(data.count), to: &central)
                append16(UInt16(nameBytes.count), to: &central)
                append16(0, to: &central)
                append16(0, to: &central)
                append16(0, to: &central)
                append16(0, to: &central)
                append32(0, to: &central)
                append32(localOffset, to: &central)
                central.append(contentsOf: nameBytes)
                manifest.append((entry.name, data.count, crc))
            }
            let centralOffset = UInt32(offset)
            try emit(central)
            var eocd = Data()
            append32(0x0605_4B50, to: &eocd)
            append16(0, to: &eocd)
            append16(0, to: &eocd)
            append16(UInt16(entries.count), to: &eocd)
            append16(UInt16(entries.count), to: &eocd)
            append32(UInt32(central.count), to: &eocd)
            append32(centralOffset, to: &eocd)
            append16(0, to: &eocd)
            try emit(eocd)
            try handle.synchronize()
            try handle.close()
            try WCAtomicFile.renameReplacing(
                temp: temp, destination: destination)
            return manifest
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
    }

    /// 内存条目流式写 zip 到文件：逐条目压缩→落盘，
    /// 不建整包 Data（write(entries:) 的 out 整包副本）。
    /// 字节布局与 write(entries:) 完全一致（同头序、
    /// 同 deflate 取舍、DOS 时间固定）；写同目录临时件、
    /// fsync 后原子改名，失败只删临时件。返回总字节数。
    @discardableResult
    static func write(
        entries: [Entry], to destination: URL
    ) throws -> Int {
        guard entries.count < 0xFFFF else {
            throw WCError("zip 条目数超过上限")
        }
        let parent = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: parent, withIntermediateDirectories: true)
        let temp = parent.appendingPathComponent(
            ".wc-zip-\(UUID().uuidString).tmp")
        do {
            guard FileManager.default.createFile(
                atPath: temp.path, contents: nil) else {
                throw WCError("无法创建 zip 临时文件")
            }
            let handle = try FileHandle(forWritingTo: temp)
            var central = Data()
            var centralEstimated = 0
            for entry in entries {
                centralEstimated += 46 + entry.name.utf8.count
            }
            central.reserveCapacity(centralEstimated)
            var offset: UInt64 = 0
            let dosDate: UInt16 = (0 << 9) | (1 << 5) | 1
            func emit(_ data: Data) throws {
                try handle.write(contentsOf: data)
                offset += UInt64(data.count)
                guard offset <= UInt64(UInt32.max) else {
                    throw WCError("zip 超过 4GB，不支持 zip64")
                }
            }
            for entry in entries {
                let nameBytes = [UInt8](entry.name.utf8)
                guard nameBytes.count <= 0xFFFF,
                      entry.data.count <= Int(UInt32.max)
                else {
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
                let localOffset = UInt32(offset)
                var local = Data()
                append32(0x0403_4B50, to: &local)
                append16(20, to: &local)
                append16(0x0800, to: &local)
                append16(method, to: &local)
                append16(0, to: &local)
                append16(dosDate, to: &local)
                append32(crc, to: &local)
                append32(UInt32(payload.count), to: &local)
                append32(UInt32(entry.data.count), to: &local)
                append16(UInt16(nameBytes.count), to: &local)
                append16(0, to: &local)
                local.append(contentsOf: nameBytes)
                try emit(local)
                try emit(payload)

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
            guard central.count <= Int(UInt32.max) else {
                throw WCError("zip 超过 4GB，不支持 zip64")
            }
            let centralOffset = UInt32(offset)
            try emit(central)
            var eocd = Data()
            append32(0x0605_4B50, to: &eocd)
            append16(0, to: &eocd)
            append16(0, to: &eocd)
            append16(UInt16(entries.count), to: &eocd)
            append16(UInt16(entries.count), to: &eocd)
            append32(UInt32(central.count), to: &eocd)
            append32(centralOffset, to: &eocd)
            append16(0, to: &eocd)
            try emit(eocd)
            try handle.synchronize()
            try handle.close()
            try WCAtomicFile.renameReplacing(
                temp: temp, destination: destination)
            return Int(offset)
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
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
                    + "（\(ByteCountFormatter.string(fromByteCount: Int64(meta.rawSize), countStyle: .file))），无法注入")
        }
        // 空条目（原始 0 字节，deflate 载荷 2 字节
        // 03 00）直接返回空，inflate 对 0 长度必抛
        // （真机 db/000002.log 实证）
        if meta.rawSize == 0 {
            guard meta.crc == 0 else {
                throw WCError(
                    "存档条目 \(meta.name) 校验失败")
            }
            return Data()
        }
        let payload = try readExact(at: meta.dataOffset,
                                    count: meta.compSize)
        let data: Data
        switch meta.method {
        case 0:
            data = payload
        case 8:
            // 兼容三种包装：raw deflate（标准 zip）、
            // zlib 头尾、gzip 头；长度对不上时按未知
            // 长度重解。最终由下面 CRC 判定真伪。
            // 候选逐个现切：旧版预先 subdata 出全部
            // 候选，首选成功也白拷近整条目一份。
            var decoded: Data?
            var candidateIndex = 0
            while decoded == nil, candidateIndex < 3 {
                var candidate: Data?
                if candidateIndex == 0 {
                    candidate = payload
                } else if candidateIndex == 1 {
                    if payload.count > 6 {
                        candidate = payload.subdata(
                            in: 2..<(payload.count - 4))
                    }
                } else if payload.count > 18,
                          payload[payload.startIndex] == 0x1F,
                          payload[payload.startIndex + 1]
                              == 0x8B {
                    candidate = payload.subdata(
                        in: 10..<(payload.count - 8))
                }
                candidateIndex += 1
                guard let candidate else { continue }
                if let exact = try? WCZip.inflateRaw(
                    candidate, expectedSize: meta.rawSize,
                    maxBytes: maxBytes) {
                    decoded = exact
                    break
                }
                if let loose = try? WCZip.inflateRaw(
                    candidate, expectedSize: nil,
                    allowHighRatio: true,
                    maxBytes: maxBytes),
                   loose.count == meta.rawSize {
                    decoded = loose
                    break
                }
            }
            guard let decoded else {
                throw WCError(
                    "存档条目 \(meta.name) 解压失败"
                    + "（压缩 \(meta.compSize) 字节 / "
                    + "原始 \(meta.rawSize) 字节），"
                    + "存档可能已损坏")
            }
            data = decoded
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
            // 本地头与中央目录必须同名同方法：注入是
            // 按中央目录名/CRC 原样拷贝本地载荷的，
            // 两边不一致时拷贝出的条目 CRC 必坏，
            // 不能只验 MANIFEST/新表就放行整包。
            let localNameLen = u16(local, 26)
            let localName = [UInt8](try readExact(
                at: UInt64(localOffset) + 30,
                count: localNameLen))
            guard u16(local, 8) == method,
                  localName == nameBytes else {
                throw WCError(
                    "zip 本地头与中央目录不一致（\(name)），"
                        + "存档可能已损坏，已拒绝处理")
            }
            let dataOffset = UInt64(localOffset) + 30
                + UInt64(localNameLen) + UInt64(u16(local, 28))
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
