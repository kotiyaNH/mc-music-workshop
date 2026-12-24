import Foundation

/// LevelDB 写入/读取子集：新 SSTable（level 0）+
/// MANIFEST VersionEdit 追加与解析。CRC32C 软件查表。
/// 外部存档表/MANIFEST 一律先验界再切片/分配。
enum WCLevelDb {

    // 与注入单表 256MB 口径对齐：整表全量驻内存，
    // 512MB 上限在手机上等于被系统杀。
    static let maxTableBytes = 256 * 1024 * 1024
    static let maxManifestBytes = 64 * 1024 * 1024
    static let maxTableEntries = 2_000_000
    static let maxDecodedBytes = 256 * 1024 * 1024
    /// 文件号真实上限（注入同口径）：超限视为异常，
    /// 防 Int64 极值 +1 溢出崩溃。
    static let maxFileNumber: Int64 = 1_000_000_000
    static let maxIndexEntries = 100_000
    static let maxLiveTables = 100_000
    static let maxLogRecords = 1_000_000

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

    // MARK: CRC32C / varint

    private static let crcTable: [UInt32] = {
        (0..<256).map { i -> UInt32 in
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0x82F6_3B78 ^ (c >> 1)) : (c >> 1)
            }
            return c
        }
    }()

    private static func crcUpdate(_ crc: UInt32, _ data: Data) -> UInt32 {
        var c = crc
        for byte in data {
            c = crcTable[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8)
        }
        return c
    }

    /// log 记录 CRC：type 字节在前、payload 在后。
    static func crc32c(_ data: Data, typeByte: Int = -1) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        if typeByte >= 0 {
            crc = crcTable[Int((crc ^ UInt32(typeByte & 0xFF)) & 0xFF)]
                ^ (crc >> 8)
        }
        crc = crcUpdate(crc, data)
        return crc ^ 0xFFFF_FFFF
    }

    /// SSTable 块尾 CRC：块内容在前、type 字节在后。
    static func crc32cBlock(_ data: Data, typeByte: Int) -> UInt32 {
        var crc = crcUpdate(0xFFFF_FFFF, data)
        crc = crcTable[Int((crc ^ UInt32(typeByte & 0xFF)) & 0xFF)]
            ^ (crc >> 8)
        return crc ^ 0xFFFF_FFFF
    }

    static func maskCrc(_ crc: UInt32) -> UInt32 {
        ((crc >> 15) | (crc << 17)) &+ 0xA282_EAD8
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
        var pos = 0
        var remaining: Int { data.count - pos }

        mutating func varint() throws -> Int64 {
            var result: UInt64 = 0
            for i in 0..<10 {
                guard pos >= 0, pos < data.count else {
                    throw WCError("LevelDB varint 截断")
                }
                let b = data[data.startIndex + pos]
                pos += 1
                if i == 9 {
                    guard b <= 1 else {
                        throw WCError("LevelDB varint 溢出")
                    }
                    result |= UInt64(b) << 63
                    return Int64(bitPattern: result)
                }
                result |= UInt64(b & 0x7F) << UInt64(7 * i)
                if b & 0x80 == 0 { return Int64(bitPattern: result) }
            }
            throw WCError("LevelDB varint 过长")
        }

        mutating func varintBounded(_ maxValue: Int) throws -> Int {
            let v = try varint()
            guard v >= 0, v <= Int64(maxValue) else {
                throw WCError("LevelDB 长度/偏移越界")
            }
            return Int(v)
        }

        mutating func lengthPrefixed() throws -> Data {
            let rawLen = try varint()
            guard rawLen >= 0, rawLen <= Int64(remaining) else {
                throw WCError("LevelDB 长度前缀越界")
            }
            let len = Int(rawLen)
            let out = data.subdata(
                in: (data.startIndex + pos)
                    ..< (data.startIndex + pos + len))
            pos += len
            return out
        }
    }

    static func fileNumberOf(_ name: String) -> Int64? {
        let base = name.split(separator: "/").last
            .map(String.init) ?? name
        if base.hasPrefix("MANIFEST-") {
            let stem = base.dropFirst("MANIFEST-".count)
            guard !stem.isEmpty, stem.count <= 10,
                  stem.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let number = Int64(stem),
                  number <= maxFileNumber
            else { return nil }
            return number
        }
        for ext in [".ldb", ".sst", ".log"] where base.hasSuffix(ext) {
            let stem = String(base.dropLast(ext.count))
            if !stem.isEmpty, stem.count <= 10,
               stem.allSatisfy({ $0.isASCII && $0.isNumber }),
               let number = Int64(stem),
               number <= maxFileNumber {
                return number
            }
            return nil
        }
        return nil
    }

    static func compareBytes(_ a: Data, _ b: Data) -> Int {
        let limit = min(a.count, b.count)
        var i = 0
        while i < limit {
            let diff = Int(a[a.startIndex + i])
                - Int(b[b.startIndex + i])
            if diff != 0 { return diff }
            i += 1
        }
        return a.count - b.count
    }

    private static func writeIntLE(_ out: inout Data, _ v: Int32) {
        let u = UInt32(bitPattern: v)
        for i in 0..<4 {
            out.append(UInt8((u >> UInt32(8 * i)) & 0xFF))
        }
    }

    private static func writeLongLE(_ out: inout Data, _ v: Int64) {
        let u = UInt64(bitPattern: v)
        for i in 0..<8 {
            out.append(UInt8((u >> UInt64(8 * i)) & 0xFF))
        }
    }

    private static func longLEBytes(_ v: Int64) -> Data {
        var out = Data()
        writeLongLE(&out, v)
        return out
    }

    private static func readIntLE(_ data: Data, _ off: Int) -> Int32 {
        var v: UInt32 = 0
        for i in 0..<4 {
            v |= UInt32(data[data.startIndex + off + i])
                << UInt32(8 * i)
        }
        return Int32(bitPattern: v)
    }

    private static func readLongLE(_ data: Data, _ off: Int) -> Int64 {
        var v: UInt64 = 0
        for i in 0..<8 {
            v |= UInt64(data[data.startIndex + off + i])
                << UInt64(8 * i)
        }
        return Int64(bitPattern: v)
    }

    // MARK: SSTable 写入

    private final class BlockBuilder {
        private(set) var buf = Data()
        private var restarts: [Int] = [0]
        private var counter = 0
        private var lastKey = Data()
        private(set) var entries = 0
        private var finished = false

        func add(key: Data, value: Data) {
            guard !finished else { return }
            var shared = 0
            if counter < 16 {
                let limit = min(lastKey.count, key.count)
                while shared < limit,
                      lastKey[lastKey.startIndex + shared]
                        == key[key.startIndex + shared] {
                    shared += 1
                }
            } else {
                restarts.append(buf.count)
                counter = 0
            }
            WCLevelDb.writeVarint(&buf, Int64(shared))
            WCLevelDb.writeVarint(&buf, Int64(key.count - shared))
            WCLevelDb.writeVarint(&buf, Int64(value.count))
            buf.append(key.dropFirst(shared))
            buf.append(value)
            lastKey = key
            counter += 1
            entries += 1
        }

        func finish() -> Data {
            finished = true
            var out = buf
            for r in restarts { WCLevelDb.writeIntLE(&out, Int32(r)) }
            WCLevelDb.writeIntLE(&out, Int32(restarts.count))
            return out
        }

        var sizeEstimate: Int { buf.count + 4 * (restarts.count + 1) }
    }

    /// 构建只含给定记录的 SSTable 并回读自校验。
    /// records 为 (userKey, value)，内部键 = userKey +
    /// 小端 ((seqStart+i)<<8 | 1)。
    static func buildTable(
        records: [(Data, Data)],
        seqStart: Int64,
        onProgress: ((Double) -> Void)? = nil
    ) throws -> TableResult {
        guard !records.isEmpty else { throw WCError("SSTable 记录为空") }
        guard records.count <= maxTableEntries else {
            throw WCError("SSTable 记录数超过上限")
        }
        guard seqStart >= 0,
              seqStart <= (Int64(1) << 56) - Int64(records.count)
        else { throw WCError("SSTable sequence 越界") }
        var totalBytes = 0
        for (k, v) in records {
            totalBytes += k.count + v.count
            guard totalBytes <= maxDecodedBytes else {
                throw WCError("SSTable 数据量超过上限")
            }
        }
        let sorted = records.sorted {
            compareBytes($0.0, $1.0) < 0
        }
        for i in 1..<sorted.count
        where compareBytes(sorted[i - 1].0, sorted[i].0) == 0 {
            throw WCError("SSTable 含重复键")
        }
        var out = Data()
        var dataBlock = BlockBuilder()
        let indexBlock = BlockBuilder()
        var pendingHandle: (Int, Int)?
        var lastKey = Data()
        var smallest = Data()
        var largest = Data()

        func writeBlock(_ raw: Data) -> (Int, Int) {
            var data = raw
            var type = 0
            if let comp = WCZip.deflateRaw(raw),
               Double(comp.count) < Double(raw.count) * 0.875 {
                data = comp
                type = 4
            }
            let handle = (out.count, data.count)
            out.append(data)
            out.append(UInt8(type))
            writeIntLE(&out, Int32(bitPattern:
                maskCrc(crc32cBlock(data, typeByte: type))))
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
            if let onProgress, i % 16 == 15 {
                onProgress(0.85 * Double(i + 1) / Double(sorted.count))
            }
            if dataBlock.sizeEstimate >= 262_144 {
                pendingHandle = writeBlock(dataBlock.finish())
                dataBlock = BlockBuilder()
            }
        }
        if dataBlock.entries > 0 {
            pendingHandle = writeBlock(dataBlock.finish())
        }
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
        writeLongLE(&footer, Int64(bitPattern: 0xDB47_7524_8B80_FB57))
        out.append(footer)
        onProgress?(0.9)
        let back = try readTable(out)
        guard back.count == sorted.count else {
            throw WCError("SSTable 回读条数不一致")
        }
        for (idx, entry) in back.enumerated() {
            guard entry.0.count >= 8,
                  compareBytes(Data(entry.0.dropLast(8)),
                               sorted[idx].0) == 0,
                  entry.1 == sorted[idx].1 else {
                throw WCError("SSTable 回读内容不一致")
            }
        }
        onProgress?(1)
        return TableResult(bytes: out, smallest: smallest,
                           largest: largest)
    }

    // MARK: SSTable 读取

    private struct BlockBudget {
        var entriesLeft: Int
        var bytesLeft: Int
    }

    private static func parseBlock(
        _ data: Data, budget: inout BlockBudget
    ) throws -> [(Data, Data)] {
        guard data.count >= 4 else { throw WCError("SSTable 块太小") }
        guard data.count <= maxDecodedBytes else {
            throw WCError("SSTable 块过大")
        }
        let restartCount = Int(readIntLE(data, data.count - 4))
        guard restartCount >= 1,
              restartCount <= (data.count - 4) / 4 else {
            throw WCError("SSTable restart 数异常")
        }
        let end = data.count - 4 - 4 * restartCount
        var prevRestart = 0
        for i in 0..<restartCount {
            let off = Int(readIntLE(data, end + 4 * i))
            guard off >= prevRestart, off <= end else {
                throw WCError("SSTable restart 偏移异常")
            }
            if i == 0, off != 0 {
                throw WCError("SSTable restart 起点异常")
            }
            prevRestart = off
        }
        var result: [(Data, Data)] = []
        var cursor = Cursor(data: data)
        var lastKey = Data()
        while cursor.pos < end {
            let startPos = cursor.pos
            let shared = try cursor.varintBounded(lastKey.count)
            let nonShared = try cursor.varintBounded(end - cursor.pos)
            let valueLen = try cursor.varintBounded(end - cursor.pos)
            guard nonShared <= end - cursor.pos,
                  valueLen <= end - cursor.pos - nonShared else {
                throw WCError("SSTable 条目长度越界")
            }
            guard budget.entriesLeft > 0 else {
                throw WCError("SSTable 条目数超过上限")
            }
            let entryBytes = shared + nonShared + valueLen
            guard entryBytes <= budget.bytesLeft else {
                throw WCError("SSTable 解码数据量超过上限")
            }
            budget.entriesLeft -= 1
            budget.bytesLeft -= entryBytes
            var key = Data(lastKey.prefix(shared))
            key.append(data.subdata(
                in: (data.startIndex + cursor.pos)
                    ..< (data.startIndex + cursor.pos + nonShared)))
            cursor.pos += nonShared
            let value = data.subdata(
                in: (data.startIndex + cursor.pos)
                    ..< (data.startIndex + cursor.pos + valueLen))
            cursor.pos += valueLen
            guard cursor.pos > startPos, cursor.pos <= end else {
                throw WCError("SSTable 条目未推进")
            }
            lastKey = key
            result.append((key, value))
        }
        guard cursor.pos == end else {
            throw WCError("SSTable 块尾对齐异常")
        }
        return result
    }

    private static func readBlock(_ table: Data, offset: Int,
                                  size: Int) throws -> Data {
        guard offset >= 0, size >= 0,
              offset <= table.count,
              size <= table.count - offset - 5 else {
            throw WCError("SSTable 块偏移/长度越界")
        }
        let raw = table.subdata(
            in: (table.startIndex + offset)
                ..< (table.startIndex + offset + size))
        let type = Int(table[table.startIndex + offset + size])
        let stored = readIntLE(table, offset + size + 1)
        guard UInt32(bitPattern: stored)
                == maskCrc(crc32cBlock(raw, typeByte: type)) else {
            throw WCError("SSTable 块 CRC 不一致")
        }
        let decoded: Data
        switch type {
        case 0:
            decoded = raw
        case 4:
            decoded = try WCZip.inflateRaw(raw,
                                           allowHighRatio: true)
        case 1:
            // Bedrock type1 = Snappy；个别网易变体是 zlib
            // 包裹。先 Snappy，失败再试 zlib 去头尾，
            // 两条都失败才报错（幻想市存档实测为 Snappy）。
            do {
                decoded = try WCZip.snappyDecompress(
                    raw, maxBytes: maxDecodedBytes)
            } catch {
                guard raw.count > 6 else { throw error }
                let stripped = raw.subdata(
                    in: (raw.startIndex + 2)..<(raw.endIndex - 4))
                decoded = try WCZip.inflateRaw(
                    stripped, allowHighRatio: true)
            }
        default:
            throw WCError("未知 SSTable 压缩类型 \(type)")
        }
        guard decoded.count <= maxDecodedBytes else {
            throw WCError("SSTable 解压块过大")
        }
        return decoded
    }

    /// 读整表全部记录（内部键含 8 字节 seq/type 尾）。
    static func readTable(_ table: Data) throws -> [(Data, Data)] {
        guard table.count >= 48 else { throw WCError("SSTable 太小") }
        guard table.count <= maxTableBytes else {
            throw WCError("SSTable 文件过大")
        }
        let footer = table.subdata(
            in: (table.endIndex - 48)..<table.endIndex)
        guard readLongLE(footer, 40)
                == Int64(bitPattern: 0xDB47_7524_8B80_FB57) else {
            throw WCError("SSTable magic 不对")
        }
        let bodyLimit = table.count - 48
        var cursor = Cursor(data: footer)
        let metaOffset = try cursor.varintBounded(bodyLimit)
        let metaSize = try cursor.varintBounded(bodyLimit)
        let indexOffset = try cursor.varintBounded(bodyLimit)
        let indexSize = try cursor.varintBounded(bodyLimit)
        guard cursor.pos <= 40 else {
            throw WCError("SSTable footer 损坏")
        }
        guard metaSize <= bodyLimit - metaOffset - 5,
              indexSize <= bodyLimit - indexOffset - 5 else {
            throw WCError("SSTable footer handle 越界")
        }
        var budget = BlockBudget(entriesLeft: maxTableEntries,
                                 bytesLeft: maxDecodedBytes)
        let indexEntries = try parseBlock(
            try readBlock(table, offset: indexOffset, size: indexSize),
            budget: &budget)
        guard indexEntries.count <= maxIndexEntries else {
            throw WCError("SSTable 索引条目过多")
        }
        var result: [(Data, Data)] = []
        var seenHandles = Set<Int64>()
        for (_, handle) in indexEntries {
            var hc = Cursor(data: handle)
            let off = try hc.varintBounded(bodyLimit)
            let sz = try hc.varintBounded(bodyLimit)
            guard hc.pos == handle.count else {
                throw WCError("SSTable 索引 handle 损坏")
            }
            guard sz <= bodyLimit - off - 5 else {
                throw WCError("SSTable 数据块 handle 越界")
            }
            let handleKey = (Int64(off) << 32)
                | Int64(UInt32(truncatingIfNeeded: sz))
            guard seenHandles.insert(handleKey).inserted else {
                throw WCError("SSTable 索引含重复块")
            }
            result.append(contentsOf: try parseBlock(
                try readBlock(table, offset: off, size: sz),
                budget: &budget))
        }
        return result
    }

    // MARK: MANIFEST

    static func buildVersionEdit(
        nextFile: Int64, lastSequence: Int64, fileNum: Int64,
        fileSize: Int64, smallest: Data, largest: Data
    ) -> Data {
        var out = Data()
        writeVarint(&out, 3); writeVarint(&out, max(nextFile, 1))
        writeVarint(&out, 4); writeVarint(&out, max(lastSequence, 0))
        writeVarint(&out, 7); writeVarint(&out, 0)
        writeVarint(&out, max(fileNum, 1))
        writeVarint(&out, max(fileSize, 0))
        writeVarint(&out, Int64(smallest.count)); out.append(smallest)
        writeVarint(&out, Int64(largest.count)); out.append(largest)
        return out
    }

    /// 全新平坦世界 MANIFEST（comparator + log/next/seq + 一张表）。
    static func buildFreshManifest(
        _ table: TableResult, lastSequence: Int64 = 1
    ) -> Data {
        var out = Data()
        let comparator = Data("leveldb.BytewiseComparator".utf8)
        writeVarint(&out, 1)
        writeVarint(&out, Int64(comparator.count))
        out.append(comparator)
        writeVarint(&out, 2); writeVarint(&out, 2)
        writeVarint(&out, 3); writeVarint(&out, 4)
        writeVarint(&out, 4)
        writeVarint(&out, max(lastSequence, 0))
        writeVarint(&out, 7); writeVarint(&out, 0)
        writeVarint(&out, 3)
        writeVarint(&out, Int64(table.bytes.count))
        writeVarint(&out, Int64(table.smallest.count))
        out.append(table.smallest)
        writeVarint(&out, Int64(table.largest.count))
        out.append(table.largest)
        return appendLogRecord(Data(), payload: out)
    }

    static func parseManifest(_ manifest: Data) throws -> ManifestInfo {
        guard manifest.count <= maxManifestBytes else {
            throw WCError("MANIFEST 过大")
        }
        var nextFile: Int64 = 0
        var lastSequence: Int64 = 0
        var sawNextFile = false
        var live = Set<Int64>()
        try readLogRecords(manifest) { payload in
            var cursor = Cursor(data: payload)
            while cursor.pos < payload.count {
                let startPos = cursor.pos
                switch try cursor.varint() {
                case 1:
                    let name = try cursor.lengthPrefixed()
                    guard name
                            == Data("leveldb.BytewiseComparator".utf8)
                    else {
                        throw WCError("MANIFEST comparator 不一致")
                    }
                case 2:
                    guard try cursor.varint() >= 0 else {
                        throw WCError("MANIFEST log_number 为负")
                    }
                case 3:
                    let v = try cursor.varint()
                    guard v > 0, v >= nextFile,
                          v <= maxFileNumber + 1 else {
                        throw WCError("MANIFEST next_file 异常")
                    }
                    nextFile = v
                    sawNextFile = true
                case 4:
                    let v = try cursor.varint()
                    // sequence 占内部键高 56 位，超限后续
                    // +1/移位溢出，解析期直接拦。
                    guard v >= 0, v >= lastSequence,
                          v < (Int64(1) << 56) - 1024 else {
                        throw WCError("MANIFEST last_sequence 异常")
                    }
                    lastSequence = v
                case 5:
                    let level = try cursor.varint()
                    guard level >= 0, level <= 16 else {
                        throw WCError("MANIFEST level 异常")
                    }
                    _ = try cursor.lengthPrefixed()
                case 6:
                    let level = try cursor.varint()
                    guard level >= 0, level <= 16 else {
                        throw WCError("MANIFEST level 异常")
                    }
                    let num = try cursor.varint()
                    guard num > 0, num <= maxFileNumber else {
                        throw WCError("MANIFEST 文件号异常")
                    }
                    live.remove(num)
                case 7:
                    let level = try cursor.varint()
                    guard level >= 0, level <= 16 else {
                        throw WCError("MANIFEST level 异常")
                    }
                    let num = try cursor.varint()
                    guard num > 0, num <= maxFileNumber else {
                        throw WCError("MANIFEST 文件号异常")
                    }
                    let fileSize = try cursor.varint()
                    guard fileSize >= 0,
                          fileSize <= Int64(maxTableBytes) else {
                        throw WCError("MANIFEST 表大小异常")
                    }
                    let smallest = try cursor.lengthPrefixed()
                    let largest = try cursor.lengthPrefixed()
                    guard compareBytes(smallest, largest) <= 0 else {
                        throw WCError("MANIFEST 键范围异常")
                    }
                    live.insert(num)
                    guard live.count <= maxLiveTables else {
                        throw WCError("MANIFEST 存活表过多")
                    }
                case 9:
                    guard try cursor.varint() >= 0 else {
                        throw WCError("MANIFEST prev_log_number 为负")
                    }
                case 100:
                    // Mojang fork 自定义标签：长度前缀字节串，
                    // 内容与存活表无关，跳过不报错
                    _ = try cursor.lengthPrefixed()
                default:
                    throw WCError("MANIFEST 含未知 VersionEdit 标签")
                }
                guard cursor.pos > startPos else {
                    throw WCError("MANIFEST 解析未推进")
                }
            }
        }
        guard sawNextFile, nextFile > 0 else {
            throw WCError("MANIFEST 缺少 next_file")
        }
        return ManifestInfo(nextFile: nextFile,
                            lastSequence: lastSequence,
                            liveTables: live)
    }

    private static func readLogRecords(
        _ data: Data, handler: (Data) throws -> Void
    ) throws {
        var fragment: Data?
        var pos = 0
        var recordCount = 0
        while pos < data.count {
            let blockRemaining = 32_768 - (pos % 32_768)
            if blockRemaining < 7 {
                let padEnd = min(pos + blockRemaining, data.count)
                for i in pos..<padEnd
                where data[data.startIndex + i] != 0 {
                    throw WCError("MANIFEST 块尾 padding 损坏")
                }
                pos += blockRemaining
                continue
            }
            if data.count - pos < 7 {
                for i in pos..<data.count
                where data[data.startIndex + i] != 0 {
                    throw WCError("MANIFEST 尾部截断")
                }
                break
            }
            let storedCrc = readIntLE(data, pos)
            let len = Int(data[data.startIndex + pos + 4])
                | (Int(data[data.startIndex + pos + 5]) << 8)
            let type = Int(data[data.startIndex + pos + 6])
            if storedCrc == 0, len == 0, type == 0 {
                pos += blockRemaining
                continue
            }
            guard len <= blockRemaining - 7,
                  pos + 7 + len <= data.count else {
                throw WCError("MANIFEST 记录长度异常")
            }
            let payload = data.subdata(
                in: (data.startIndex + pos + 7)
                    ..< (data.startIndex + pos + 7 + len))
            guard maskCrc(crc32c(payload, typeByte: type))
                    == UInt32(bitPattern: storedCrc) else {
                throw WCError("MANIFEST CRC 校验失败")
            }
            pos += 7 + len
            recordCount += 1
            guard recordCount <= maxLogRecords else {
                throw WCError("MANIFEST 记录数超过上限")
            }
            switch type {
            case 1:
                guard fragment == nil else {
                    throw WCError("MANIFEST 分片未完成")
                }
                try handler(payload)
            case 2:
                guard fragment == nil else {
                    throw WCError("MANIFEST 分片未完成")
                }
                fragment = payload
            case 3:
                guard fragment != nil else {
                    throw WCError("MANIFEST 分片缺少起始片")
                }
                fragment?.append(payload)
                guard (fragment?.count ?? 0) <= maxManifestBytes else {
                    throw WCError("MANIFEST 分片过大")
                }
            case 4:
                guard var full = fragment else {
                    throw WCError("MANIFEST 分片缺少起始片")
                }
                full.append(payload)
                guard full.count <= maxManifestBytes else {
                    throw WCError("MANIFEST 分片过大")
                }
                fragment = nil
                try handler(full)
            default:
                throw WCError("MANIFEST 记录类型异常 \(type)")
            }
        }
        guard fragment == nil else {
            throw WCError("MANIFEST 分片未完成")
        }
    }

    /// 按 log 格式追加一条记录（padding/分片与旧版一致）。
    static func appendLogRecord(_ existing: Data,
                                payload: Data) -> Data {
        var out = existing
        var blockOffset = existing.count % 32_768
        var remaining = payload.count
        var offset = 0
        var first = true
        while true {
            var blockRemaining = 32_768 - blockOffset
            if blockRemaining < 7 {
                out.append(Data(repeating: 0, count: blockRemaining))
                blockOffset = 0
                blockRemaining = 32_768
            }
            let capacity = blockRemaining - 7
            let fragmentLen = min(remaining, capacity)
            let last = fragmentLen == remaining
            let type: Int
            if first, last { type = 1 }
            else if first { type = 2 }
            else if last { type = 4 }
            else { type = 3 }
            let fragment = payload.subdata(
                in: (payload.startIndex + offset)
                    ..< (payload.startIndex + offset + fragmentLen))
            writeIntLE(&out, Int32(bitPattern:
                maskCrc(crc32c(fragment, typeByte: type))))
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
