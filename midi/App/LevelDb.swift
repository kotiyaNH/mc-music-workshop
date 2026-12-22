import Foundation

/// LevelDB 写入子集：新 SSTable（level 0）+ MANIFEST VersionEdit 追加。
/// 移植自安卓 engine/LevelDb.kt：先写表并自校验，再追加 MANIFEST。
/// CRC32C 软件查表（Castagnoli 多项式），deflate 用 Compression 框架。
enum LevelDb {

    struct TableResult {
        var bytes: Data
        var smallest: Data
        var largest: Data
    }

    struct ManifestInfo {
        var nextFile: Int64
        var lastSequence: Int64
        var liveTables: Set<Int64>
    }

    // MARK: - crc32c / varint

    private static let crcTable: [UInt32] = {
        (0..<256).map { i -> UInt32 in
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0x82F63B78 ^ (c >> 1)) : (c >> 1)
            }
            return c
        }
    }()

    private static func crc32cUpdate(_ crc: UInt32, _ data: Data) -> UInt32 {
        var c = crc
        for byte in data {
            c = crcTable[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8)
        }
        return c
    }

    /// log 记录 CRC：type 字节在前、payload 在后（LevelDB log 格式）。
    static func crc32c(_ data: Data, typeByte: Int = -1) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        if typeByte >= 0 {
            crc = crcTable[Int((crc ^ UInt32(typeByte & 0xFF)) & 0xFF)] ^ (crc >> 8)
        }
        crc = crc32cUpdate(crc, data)
        return crc ^ 0xFFFFFFFF
    }

    /// SSTable 块尾 CRC：块内容在前、type 字节在后（与 log 相反）。
    static func crc32cBlock(_ data: Data, typeByte: Int) -> UInt32 {
        var crc = crc32cUpdate(0xFFFFFFFF, data)
        crc = crcTable[Int((crc ^ UInt32(typeByte & 0xFF)) & 0xFF)] ^ (crc >> 8)
        return crc ^ 0xFFFFFFFF
    }

    static func maskCrc(_ crc: UInt32) -> UInt32 {
        ((crc >> 15) | (crc << 17)) &+ 0xA282EAD8
    }

    static func writeVarint(_ out: inout Data, _ value: Int64) {
        var v = UInt64(bitPattern: value)
        while v >= 0x80 {
            out.append(UInt8((v & 0x7F) | 0x80))
            v >>= 7
        }
        out.append(UInt8(v))
    }

    static func varintBytes(_ value: Int64) -> Data {
        var out = Data()
        writeVarint(&out, value)
        return out
    }

    private struct Cursor {
        var data: Data
        var pos: Int = 0
        mutating func varint() -> Int64 {
            var result: UInt64 = 0
            var shift: UInt64 = 0
            while pos < data.count {
                let b = data[data.startIndex + pos]
                pos += 1
                result |= UInt64(b & 0x7F) << shift
                if b & 0x80 == 0 { break }
                shift += 7
            }
            return Int64(bitPattern: result)
        }
        mutating func skip(_ n: Int) { pos += n }
    }

    static func fileNumberOf(_ name: String) -> Int64? {
        let base = name.split(separator: "/").last.map(String.init) ?? name
        if base.hasPrefix("MANIFEST-") {
            return Int64(base.dropFirst("MANIFEST-".count))
        }
        for ext in [".ldb", ".sst", ".log"] where base.hasSuffix(ext) {
            let stem = String(base.dropLast(ext.count))
            if !stem.isEmpty, stem.allSatisfy({ $0.isNumber }) {
                return Int64(stem)
            }
            return nil
        }
        return nil
    }

    // MARK: - SSTable 写入

    private final class BlockBuilder {
        private(set) var buf = Data()
        private var restarts: [Int] = [0]
        private var counter = 0
        private var lastKey = Data()
        private(set) var entries = 0

        func add(key: Data, value: Data) {
            var shared = 0
            if counter < 16 {
                let limit = min(lastKey.count, key.count)
                while shared < limit &&
                    lastKey[lastKey.startIndex + shared] == key[key.startIndex + shared] {
                    shared += 1
                }
            } else {
                restarts.append(buf.count)
                counter = 0
            }
            LevelDb.writeVarint(&buf, Int64(shared))
            LevelDb.writeVarint(&buf, Int64(key.count - shared))
            LevelDb.writeVarint(&buf, Int64(value.count))
            buf.append(key.dropFirst(shared))
            buf.append(value)
            lastKey = key
            counter += 1
            entries += 1
        }

        func finish() -> Data {
            var out = buf
            for r in restarts { LevelDb.writeIntLE(&out, Int32(r)) }
            LevelDb.writeIntLE(&out, Int32(restarts.count))
            return out
        }

        var sizeEstimate: Int { buf.count + 4 * (restarts.count + 1) }
    }

    fileprivate static func writeIntLE(_ out: inout Data, _ v: Int32) {
        let u = UInt32(bitPattern: v)
        for i in 0..<4 { out.append(UInt8((u >> UInt32(8 * i)) & 0xFF)) }
    }

    private static func writeLongLE(_ out: inout Data, _ v: Int64) {
        let u = UInt64(bitPattern: v)
        for i in 0..<8 { out.append(UInt8((u >> UInt64(8 * i)) & 0xFF)) }
    }

    private static func longLEBytes(_ v: Int64) -> Data {
        var out = Data()
        writeLongLE(&out, v)
        return out
    }

    static func compareBytes(_ a: Data, _ b: Data) -> Int {
        let limit = min(a.count, b.count)
        var i = 0
        while i < limit {
            let diff = Int(a[a.startIndex + i]) - Int(b[b.startIndex + i])
            if diff != 0 { return diff }
            i += 1
        }
        return a.count - b.count
    }

    /// 构建一张只含给定记录的 SSTable。records 为 (userKey, value)，
    /// 内部键 = userKey + 小端 ((seq+i)<<8 | 1)。
    static func buildTable(
        records: [(Data, Data)],
        seqStart: Int64,
        onProgress: ((Float) -> Void)? = nil
    ) throws -> TableResult {
        guard !records.isEmpty else { throw EngineError("SSTable 记录为空") }
        let sorted = records.sorted { compareBytes($0.0, $1.0) < 0 }
        var out = Data()
        var dataBlock = BlockBuilder()
        let indexBlock = BlockBuilder()
        var pendingHandle: (Int, Int)? = nil
        var lastKey = Data()
        var smallest = Data()
        var largest = Data()

        func writeBlock(_ raw: Data) -> (Int, Int) {
            // 压缩后不足 87.5% 才用 type 4（raw deflate），否则 stored type 0
            var data = raw
            var type = 0
            if let comp = ZipArchive.deflateRaw(raw),
               Double(comp.count) < Double(raw.count) * 0.875 {
                data = comp
                type = 4
            }
            let handle = (out.count, data.count)
            out.append(data)
            out.append(UInt8(type))
            writeIntLE(&out, Int32(bitPattern: maskCrc(crc32cBlock(data, typeByte: type))))
            return handle
        }

        for (i, record) in sorted.enumerated() {
            let (userKey, value) = record
            var ikey = userKey
            ikey.append(longLEBytes(((seqStart + Int64(i)) << 8) | 1))
            if let pending = pendingHandle {
                var handleBytes = varintBytes(Int64(pending.0))
                handleBytes.append(varintBytes(Int64(pending.1)))
                indexBlock.add(key: lastKey, value: handleBytes)
                pendingHandle = nil
            }
            if i == 0 { smallest = ikey }
            largest = ikey
            lastKey = ikey
            dataBlock.add(key: ikey, value: value)
            if let onProgress = onProgress, i % 16 == 15 {
                onProgress(0.85 * Float(i + 1) / Float(sorted.count))
            }
            if dataBlock.sizeEstimate >= 262144 {
                pendingHandle = writeBlock(dataBlock.finish())
                // finish 后必须换新 builder，否则后续记录会追加到已封口的块尾
                dataBlock = BlockBuilder()
            }
        }
        if dataBlock.entries > 0 { pendingHandle = writeBlock(dataBlock.finish()) }
        if let pending = pendingHandle {
            var handleBytes = varintBytes(Int64(pending.0))
            handleBytes.append(varintBytes(Int64(pending.1)))
            indexBlock.add(key: lastKey, value: handleBytes)
        }
        let meta = writeBlock(BlockBuilder().finish())
        let index = writeBlock(indexBlock.finish())
        var footer = Data()
        footer.append(varintBytes(Int64(meta.0)))
        footer.append(varintBytes(Int64(meta.1)))
        footer.append(varintBytes(Int64(index.0)))
        footer.append(varintBytes(Int64(index.1)))
        while footer.count < 40 { footer.append(0) }
        writeLongLE(&footer, Int64(bitPattern: 0xDB4775248B80FB57))
        out.append(footer)
        let bytes = out
        onProgress?(0.9)
        // 自校验：回读全部记录
        let back = try readTable(bytes)
        guard back.count == sorted.count else {
            throw EngineError("SSTable 回读条数不一致")
        }
        onProgress?(1)
        return TableResult(bytes: bytes, smallest: smallest, largest: largest)
    }

    // MARK: - SSTable 读取（校验 / 扫最大 sequence）

    private static func parseBlock(_ data: Data) -> [(Data, Data)] {
        guard data.count >= 4 else { return [] }
        let restartCount = Int(readIntLE(data, data.count - 4))
        let end = data.count - 4 - 4 * restartCount
        var result: [(Data, Data)] = []
        var cursor = Cursor(data: data)
        var lastKey = Data()
        while cursor.pos < end {
            let shared = Int(cursor.varint())
            let nonShared = Int(cursor.varint())
            let valueLen = Int(cursor.varint())
            var key = Data(lastKey.prefix(shared))
            key.append(data.subdata(in: (data.startIndex + cursor.pos)..<(data.startIndex + cursor.pos + nonShared)))
            cursor.skip(nonShared)
            let value = data.subdata(in: (data.startIndex + cursor.pos)..<(data.startIndex + cursor.pos + valueLen))
            cursor.skip(valueLen)
            lastKey = key
            result.append((key, value))
        }
        return result
    }

    private static func readIntLE(_ data: Data, _ off: Int) -> Int32 {
        var v: UInt32 = 0
        for i in 0..<4 {
            v |= UInt32(data[data.startIndex + off + i]) << UInt32(8 * i)
        }
        return Int32(bitPattern: v)
    }

    private static func readLongLE(_ data: Data, _ off: Int) -> Int64 {
        var v: UInt64 = 0
        for i in 0..<8 {
            v |= UInt64(data[data.startIndex + off + i]) << UInt64(8 * i)
        }
        return Int64(bitPattern: v)
    }

    private static func readBlock(_ table: Data, offset: Int, size: Int) throws -> Data {
        let raw = table.subdata(in: (table.startIndex + offset)..<(table.startIndex + offset + size))
        let type = Int(table[table.startIndex + offset + size])
        let stored = readIntLE(table, offset + size + 1)
        guard UInt32(bitPattern: stored) == maskCrc(crc32cBlock(raw, typeByte: type)) else {
            throw EngineError("SSTable 块 CRC 不一致")
        }
        switch type {
        case 0:
            return raw
        case 4:
            // raw deflate（MC LevelDB 实际格式）
            return try ZipArchive.inflateRaw(raw)
        case 1:
            // zlib 包装：剥 2 字节头 + 4 字节 Adler 后 raw inflate
            guard raw.count > 6 else { throw EngineError("SSTable zlib 块损坏") }
            let stripped = raw.subdata(in: (raw.startIndex + 2)..<(raw.endIndex - 4))
            return try ZipArchive.inflateRaw(stripped)
        default:
            throw EngineError("未知 SSTable 压缩类型 \(type)")
        }
    }

    static func readTable(_ table: Data) throws -> [(Data, Data)] {
        guard table.count >= 48 else { throw EngineError("SSTable 太小") }
        let footer = table.subdata(in: (table.endIndex - 48)..<table.endIndex)
        guard readLongLE(footer, 40) == Int64(bitPattern: 0xDB4775248B80FB57) else {
            throw EngineError("SSTable magic 不对")
        }
        var cursor = Cursor(data: footer)
        _ = cursor.varint(); _ = cursor.varint() // metaindex handle
        let indexOffset = Int(cursor.varint())
        let indexSize = Int(cursor.varint())
        var result: [(Data, Data)] = []
        for (_, handle) in parseBlock(try readBlock(table, offset: indexOffset, size: indexSize)) {
            var hc = Cursor(data: handle)
            let off = Int(hc.varint())
            let sz = Int(hc.varint())
            result.append(contentsOf: parseBlock(try readBlock(table, offset: off, size: sz)))
        }
        return result
    }

    static func maxSequenceInTable(_ table: Data) throws -> Int64 {
        var maxSeq: Int64 = 0
        for (ikey, _) in try readTable(table) where ikey.count >= 8 {
            let tag = readLongLE(ikey, ikey.count - 8)
            let seq = Int64(bitPattern: UInt64(bitPattern: tag) >> 8)
            if seq > maxSeq { maxSeq = seq }
        }
        return maxSeq
    }

    // MARK: - MANIFEST

    static func buildVersionEdit(
        nextFile: Int64,
        lastSequence: Int64,
        fileNum: Int64,
        fileSize: Int64,
        smallest: Data,
        largest: Data
    ) -> Data {
        var out = Data()
        writeVarint(&out, 3); writeVarint(&out, nextFile)
        writeVarint(&out, 4); writeVarint(&out, lastSequence)
        writeVarint(&out, 7); writeVarint(&out, 0) // level 0
        writeVarint(&out, fileNum)
        writeVarint(&out, fileSize)
        writeVarint(&out, Int64(smallest.count)); out.append(smallest)
        writeVarint(&out, Int64(largest.count)); out.append(largest)
        return out
    }

    /// 全新平坦世界 MANIFEST：comparator + log/next/seq + 一张表（与安卓一致）。
    static func buildFreshManifest(_ table: TableResult, lastSequence: Int64 = 1) -> Data {
        var out = Data()
        let comparator = Data("leveldb.BytewiseComparator".utf8)
        writeVarint(&out, 1); writeVarint(&out, Int64(comparator.count)); out.append(comparator)
        writeVarint(&out, 2); writeVarint(&out, 2) // log_number
        writeVarint(&out, 3); writeVarint(&out, 4) // next_file
        writeVarint(&out, 4); writeVarint(&out, lastSequence) // last_sequence
        writeVarint(&out, 7); writeVarint(&out, 0)
        writeVarint(&out, 3) // file number 000003.ldb
        writeVarint(&out, Int64(table.bytes.count))
        writeVarint(&out, Int64(table.smallest.count)); out.append(table.smallest)
        writeVarint(&out, Int64(table.largest.count)); out.append(table.largest)
        return appendLogRecord(Data(), payload: out)
    }

    static func parseManifest(_ manifest: Data) throws -> ManifestInfo {
        var nextFile: Int64 = 0
        var lastSequence: Int64 = 0
        var live = Set<Int64>()
        try readLogRecords(manifest) { payload in
            var cursor = Cursor(data: payload)
            while cursor.pos < payload.count {
                switch Int(cursor.varint()) {
                case 1:
                    cursor.skip(Int(cursor.varint()))
                case 2:
                    _ = cursor.varint()
                case 3:
                    nextFile = cursor.varint()
                case 4:
                    lastSequence = cursor.varint()
                case 5:
                    _ = cursor.varint(); cursor.skip(Int(cursor.varint()))
                case 6:
                    _ = cursor.varint(); live.remove(cursor.varint())
                case 7:
                    _ = cursor.varint()
                    live.insert(cursor.varint())
                    _ = cursor.varint()
                    cursor.skip(Int(cursor.varint()))
                    cursor.skip(Int(cursor.varint()))
                case 9:
                    _ = cursor.varint()
                default:
                    throw EngineError("MANIFEST 含未知 VersionEdit 标签")
                }
            }
        }
        return ManifestInfo(nextFile: nextFile, lastSequence: lastSequence, liveTables: live)
    }

    private static func readLogRecords(
        _ data: Data,
        handler: (Data) throws -> Void
    ) throws {
        var fragment: Data? = nil
        var pos = 0
        while pos < data.count {
            let blockRemaining = 32768 - (pos % 32768)
            if blockRemaining < 7 {
                pos += blockRemaining
                continue
            }
            if data.count - pos < 7 { break }
            let storedCrc = readIntLE(data, pos)
            let len = Int(data[data.startIndex + pos + 4]) |
                (Int(data[data.startIndex + pos + 5]) << 8)
            let type = Int(data[data.startIndex + pos + 6])
            if storedCrc == 0 && len == 0 && type == 0 {
                pos += blockRemaining
                continue
            }
            guard len <= blockRemaining - 7 && pos + 7 + len <= data.count else {
                throw EngineError("MANIFEST 记录长度异常")
            }
            let payload = data.subdata(
                in: (data.startIndex + pos + 7)..<(data.startIndex + pos + 7 + len)
            )
            guard maskCrc(crc32c(payload, typeByte: type)) == UInt32(bitPattern: storedCrc) else {
                throw EngineError("MANIFEST CRC 校验失败")
            }
            pos += 7 + len
            switch type {
            case 1:
                fragment = nil
                try handler(payload)
            case 2:
                fragment = payload
            case 3:
                fragment?.append(payload)
            case 4:
                var full = fragment ?? Data()
                full.append(payload)
                fragment = nil
                try handler(full)
            default:
                throw EngineError("MANIFEST 记录类型异常 \(type)")
            }
        }
    }

    /// 按 log 格式追加一条记录（padding / 分片处理与安卓一致）。
    static func appendLogRecord(_ existing: Data, payload: Data) -> Data {
        var out = existing
        var blockOffset = existing.count % 32768
        var remaining = payload.count
        var offset = 0
        var first = true
        while true {
            var blockRemaining = 32768 - blockOffset
            if blockRemaining < 7 {
                out.append(Data(repeating: 0, count: blockRemaining))
                blockOffset = 0
                blockRemaining = 32768
            }
            let capacity = blockRemaining - 7
            let fragmentLen = min(remaining, capacity)
            let last = fragmentLen == remaining
            let type: Int
            if first && last { type = 1 }
            else if first { type = 2 }
            else if last { type = 4 }
            else { type = 3 }
            let fragment = payload.subdata(
                in: (payload.startIndex + offset)..<(payload.startIndex + offset + fragmentLen)
            )
            writeIntLE(&out, Int32(bitPattern: maskCrc(crc32c(fragment, typeByte: type))))
            out.append(UInt8(fragmentLen & 0xFF))
            out.append(UInt8((fragmentLen >> 8) & 0xFF))
            out.append(UInt8(type))
            out.append(fragment)
            offset += fragmentLen
            remaining -= fragmentLen
            blockOffset += 7 + fragmentLen
            first = false
            if last { break }
        }
        return out
    }
}
