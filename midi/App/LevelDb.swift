import Foundation

/// LevelDB 写入子集：新 SSTable（level 0）+ MANIFEST VersionEdit 追加。
/// 移植自安卓 engine/LevelDb.kt：先写表并自校验，再追加 MANIFEST。
/// CRC32C 软件查表（Castagnoli 多项式），deflate 用 Compression 框架。
enum LevelDb {

    // 26.4.6 安全上限（审计7-C P0-5..8/P1-1,10..13）：外部存档表/MANIFEST
    // 一律先验界再切片/分配，超限抛 EngineError，不零填充不静默截断。
    static let maxTableBytes = 512 * 1024 * 1024
    static let maxManifestBytes = 64 * 1024 * 1024
    static let maxTableEntries = 4_000_000
    static let maxDecodedBytes = 512 * 1024 * 1024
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
        var remaining: Int { data.count - pos }
        /// varint64：至多 10 字节、shift<64、第 10 字节只许 bit0；
        /// EOF 未终止/超长抛错（旧版 overshift trap 且高位静默丢失翻符号）。
        mutating func varint() throws -> Int64 {
            var result: UInt64 = 0
            for i in 0..<10 {
                guard pos >= 0, pos < data.count else {
                    throw EngineError("LevelDB varint 截断")
                }
                let b = data[data.startIndex + pos]
                pos += 1
                if i == 9 {
                    guard b <= 1 else { throw EngineError("LevelDB varint 溢出") }
                    result |= UInt64(b) << 63
                    return Int64(bitPattern: result)
                }
                result |= UInt64(b & 0x7F) << UInt64(7 * i)
                if b & 0x80 == 0 { return Int64(bitPattern: result) }
            }
            throw EngineError("LevelDB varint 过长")
        }
        /// 非负且不超过上限的 varint（长度/偏移专用，先验界再用）。
        mutating func varintBounded(_ maxValue: Int) throws -> Int {
            let v = try varint()
            guard v >= 0, v <= Int64(maxValue) else {
                throw EngineError("LevelDB 长度/偏移越界")
            }
            return Int(v)
        }
        mutating func skip(_ n: Int) throws {
            guard n >= 0, n <= remaining else {
                throw EngineError("LevelDB 跳过长度越界")
            }
            pos += n
        }
        /// 读长度前缀字节串：长度非负且 ≤ 剩余才切片。
        mutating func lengthPrefixed() throws -> Data {
            // 长度须 ≤ 读完 varint 后的剩余字节（不能含 varint 自身）
            let rawLen = try varint()
            guard rawLen >= 0, rawLen <= Int64(remaining) else {
                throw EngineError("LevelDB 长度前缀越界")
            }
            let len = Int(rawLen)
            let out = data.subdata(
                in: (data.startIndex + pos)..<(data.startIndex + pos + len))
            pos += len
            return out
        }
    }

    static func fileNumberOf(_ name: String) -> Int64? {
        let base = name.split(separator: "/").last.map(String.init) ?? name
        if base.hasPrefix("MANIFEST-") {
            let stem = base.dropFirst("MANIFEST-".count)
            guard !stem.isEmpty,
                  stem.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            return Int64(stem)
        }
        for ext in [".ldb", ".sst", ".log"] where base.hasSuffix(ext) {
            let stem = String(base.dropLast(ext.count))
            if !stem.isEmpty, stem.allSatisfy({ $0.isASCII && $0.isNumber }) {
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
        private var finished = false

        func add(key: Data, value: Data) {
            guard !finished else { return } // finish 后封口，防追加到已封块尾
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
            finished = true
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
        guard records.count <= maxTableEntries else {
            throw EngineError("SSTable 记录数超过上限")
        }
        // sequence 须落在 56 位内且 seqStart+i 不溢出（内部键 (seq<<8)|type）
        guard seqStart >= 0,
              seqStart <= (Int64(1) << 56) - Int64(records.count) else {
            throw EngineError("SSTable sequence 越界")
        }
        var totalBytes = 0
        for (k, v) in records {
            totalBytes += k.count + v.count
            guard totalBytes <= maxDecodedBytes else {
                throw EngineError("SSTable 数据量超过上限")
            }
        }
        let sorted = records.sorted { compareBytes($0.0, $1.0) < 0 }
        // 重复 userKey 拒绝：内部键序（seq 降）下取舍不可控，宁可报错
        for i in 1..<sorted.count where compareBytes(sorted[i - 1].0, sorted[i].0) == 0 {
            throw EngineError("SSTable 含重复键")
        }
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
        // 自校验逐条比对键（去 8 字节内部键尾）与值，不只比条数
        for (idx, entry) in back.enumerated() {
            let userKey = entry.0.dropLast(8)
            guard entry.0.count >= 8,
                  compareBytes(Data(userKey), sorted[idx].0) == 0,
                  entry.1 == sorted[idx].1 else {
                throw EngineError("SSTable 回读内容不一致")
            }
        }
        onProgress?(1)
        return TableResult(bytes: bytes, smallest: smallest, largest: largest)
    }

    // MARK: - SSTable 读取（校验 / 扫最大 sequence）

    /// 解析块预算：总条数/总解码字节跨块累计封顶，防重复 handle 内存放大。
    private struct BlockBudget {
        var entriesLeft: Int
        var bytesLeft: Int
    }

    private static func parseBlock(
        _ data: Data, budget: inout BlockBudget
    ) throws -> [(Data, Data)] {
        guard data.count >= 4 else { throw EngineError("SSTable 块太小") }
        guard data.count <= maxDecodedBytes else {
            throw EngineError("SSTable 块过大")
        }
        let restartCount = Int(readIntLE(data, data.count - 4))
        // restartCount 非负且 restart 数组须落在块内，先验界再算 end
        guard restartCount >= 1,
              restartCount <= (data.count - 4) / 4 else {
            throw EngineError("SSTable restart 数异常")
        }
        let end = data.count - 4 - 4 * restartCount
        // restart 偏移：首个为 0、单调不减、且不越过条目区
        var prevRestart = 0
        for i in 0..<restartCount {
            let off = Int(readIntLE(data, end + 4 * i))
            guard off >= prevRestart, off <= end else {
                throw EngineError("SSTable restart 偏移异常")
            }
            if i == 0, off != 0 { throw EngineError("SSTable restart 起点异常") }
            prevRestart = off
        }
        var result: [(Data, Data)] = []
        var cursor = Cursor(data: data)
        var lastKey = Data()
        while cursor.pos < end {
            let startPos = cursor.pos
            // 三个长度全部先验界：非负、shared≤lastKey、key/value 不越条目区
            let shared = try cursor.varintBounded(lastKey.count)
            let nonShared = try cursor.varintBounded(end - cursor.pos)
            let valueLen = try cursor.varintBounded(end - cursor.pos)
            guard nonShared <= end - cursor.pos,
                  valueLen <= end - cursor.pos - nonShared else {
                throw EngineError("SSTable 条目长度越界")
            }
            guard budget.entriesLeft > 0 else {
                throw EngineError("SSTable 条目数超过上限")
            }
            let entryBytes = shared + nonShared + valueLen
            guard entryBytes <= budget.bytesLeft else {
                throw EngineError("SSTable 解码数据量超过上限")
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
            // 防死循环：每条至少推进 3 个 varint 字节，显式断言推进
            guard cursor.pos > startPos, cursor.pos <= end else {
                throw EngineError("SSTable 条目未推进")
            }
            lastKey = key
            result.append((key, value))
        }
        guard cursor.pos == end else { throw EngineError("SSTable 块尾对齐异常") }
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
        // 偏移/长度先校验（含 5 字节 type+CRC 尾）再切片，CRC 在其后
        guard offset >= 0, size >= 0,
              offset <= table.count,
              size <= table.count - offset - 5 else {
            throw EngineError("SSTable 块偏移/长度越界")
        }
        let raw = table.subdata(in: (table.startIndex + offset)..<(table.startIndex + offset + size))
        let type = Int(table[table.startIndex + offset + size])
        let stored = readIntLE(table, offset + size + 1)
        guard UInt32(bitPattern: stored) == maskCrc(crc32cBlock(raw, typeByte: type)) else {
            throw EngineError("SSTable 块 CRC 不一致")
        }
        let decoded: Data
        switch type {
        case 0:
            decoded = raw
        case 4:
            // raw deflate（MC LevelDB 实际格式）
            decoded = try ZipArchive.inflateRaw(raw)
        case 1:
            // zlib 包装：剥 2 字节头 + 4 字节 Adler 后 raw inflate
            guard raw.count > 6 else { throw EngineError("SSTable zlib 块损坏") }
            let stripped = raw.subdata(in: (raw.startIndex + 2)..<(raw.endIndex - 4))
            decoded = try ZipArchive.inflateRaw(stripped)
        default:
            throw EngineError("未知 SSTable 压缩类型 \(type)")
        }
        guard decoded.count <= maxDecodedBytes else {
            throw EngineError("SSTable 解压块过大")
        }
        return decoded
    }

    static func readTable(_ table: Data) throws -> [(Data, Data)] {
        guard table.count >= 48 else { throw EngineError("SSTable 太小") }
        guard table.count <= maxTableBytes else { throw EngineError("SSTable 文件过大") }
        let footer = table.subdata(in: (table.endIndex - 48)..<table.endIndex)
        guard readLongLE(footer, 40) == Int64(bitPattern: 0xDB4775248B80FB57) else {
            throw EngineError("SSTable magic 不对")
        }
        // footer 两 handle 均验界：块须完整落在 footer 之前的表内
        let bodyLimit = table.count - 48
        var cursor = Cursor(data: footer)
        let metaOffset = try cursor.varintBounded(bodyLimit)
        let metaSize = try cursor.varintBounded(bodyLimit)
        let indexOffset = try cursor.varintBounded(bodyLimit)
        let indexSize = try cursor.varintBounded(bodyLimit)
        guard cursor.pos <= 40 else { throw EngineError("SSTable footer 损坏") }
        guard metaSize <= bodyLimit - metaOffset - 5,
              indexSize <= bodyLimit - indexOffset - 5 else {
            throw EngineError("SSTable footer handle 越界")
        }
        var budget = BlockBudget(
            entriesLeft: maxTableEntries, bytesLeft: maxDecodedBytes)
        let indexEntries = try parseBlock(
            try readBlock(table, offset: indexOffset, size: indexSize),
            budget: &budget)
        guard indexEntries.count <= maxIndexEntries else {
            throw EngineError("SSTable 索引条目过多")
        }
        var result: [(Data, Data)] = []
        var seenHandles = Set<Int64>()
        for (_, handle) in indexEntries {
            var hc = Cursor(data: handle)
            let off = try hc.varintBounded(bodyLimit)
            let sz = try hc.varintBounded(bodyLimit)
            guard hc.pos == handle.count else {
                throw EngineError("SSTable 索引 handle 损坏")
            }
            guard sz <= bodyLimit - off - 5 else {
                throw EngineError("SSTable 数据块 handle 越界")
            }
            // 重复 handle 指向同一块会重复解码放大内存，直接拒绝
            let handleKey = (Int64(off) << 32) | Int64(UInt32(truncatingIfNeeded: sz))
            guard seenHandles.insert(handleKey).inserted else {
                throw EngineError("SSTable 索引含重复块")
            }
            result.append(contentsOf: try parseBlock(
                try readBlock(table, offset: off, size: sz), budget: &budget))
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
        // 签名非 throwing：入参钳制到合法域，防写出负文件号/负尺寸的坏 edit
        var out = Data()
        writeVarint(&out, 3); writeVarint(&out, max(nextFile, 1))
        writeVarint(&out, 4); writeVarint(&out, max(lastSequence, 0))
        writeVarint(&out, 7); writeVarint(&out, 0) // level 0
        writeVarint(&out, max(fileNum, 1))
        writeVarint(&out, max(fileSize, 0))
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
        writeVarint(&out, 4); writeVarint(&out, max(lastSequence, 0)) // last_sequence
        writeVarint(&out, 7); writeVarint(&out, 0)
        writeVarint(&out, 3) // file number 000003.ldb
        writeVarint(&out, Int64(table.bytes.count))
        writeVarint(&out, Int64(table.smallest.count)); out.append(table.smallest)
        writeVarint(&out, Int64(table.largest.count)); out.append(table.largest)
        return appendLogRecord(Data(), payload: out)
    }

    static func parseManifest(_ manifest: Data) throws -> ManifestInfo {
        guard manifest.count <= maxManifestBytes else {
            throw EngineError("MANIFEST 过大")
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
                case 1: // comparator：内容必须与预期一致
                    let name = try cursor.lengthPrefixed()
                    guard name == Data("leveldb.BytewiseComparator".utf8) else {
                        throw EngineError("MANIFEST comparator 不一致")
                    }
                case 2: // log_number
                    guard try cursor.varint() >= 0 else {
                        throw EngineError("MANIFEST log_number 为负")
                    }
                case 3: // next_file：>0 且不回退（防复用文件号覆盖现存表）
                    let v = try cursor.varint()
                    guard v > 0, v >= nextFile else {
                        throw EngineError("MANIFEST next_file 异常")
                    }
                    nextFile = v
                    sawNextFile = true
                case 4: // last_sequence：≥0 且不回退
                    let v = try cursor.varint()
                    guard v >= 0, v >= lastSequence else {
                        throw EngineError("MANIFEST last_sequence 异常")
                    }
                    lastSequence = v
                case 5: // compact_pointer：level + 长度前缀 key，跳过须验界
                    let level = try cursor.varint()
                    guard level >= 0, level <= 16 else {
                        throw EngineError("MANIFEST level 异常")
                    }
                    _ = try cursor.lengthPrefixed()
                case 6: // deleted_file
                    let level = try cursor.varint()
                    guard level >= 0, level <= 16 else {
                        throw EngineError("MANIFEST level 异常")
                    }
                    let num = try cursor.varint()
                    guard num > 0 else { throw EngineError("MANIFEST 文件号异常") }
                    live.remove(num)
                case 7: // new_file：level/fileNum/fileSize/keys 全验语义
                    let level = try cursor.varint()
                    guard level >= 0, level <= 16 else {
                        throw EngineError("MANIFEST level 异常")
                    }
                    let num = try cursor.varint()
                    guard num > 0 else { throw EngineError("MANIFEST 文件号异常") }
                    let fileSize = try cursor.varint()
                    guard fileSize >= 0, fileSize <= Int64(maxTableBytes) else {
                        throw EngineError("MANIFEST 表大小异常")
                    }
                    let smallest = try cursor.lengthPrefixed()
                    let largest = try cursor.lengthPrefixed()
                    guard compareBytes(smallest, largest) <= 0 else {
                        throw EngineError("MANIFEST 键范围异常")
                    }
                    live.insert(num)
                    guard live.count <= maxLiveTables else {
                        throw EngineError("MANIFEST 存活表过多")
                    }
                case 9: // prev_log_number
                    guard try cursor.varint() >= 0 else {
                        throw EngineError("MANIFEST prev_log_number 为负")
                    }
                default:
                    throw EngineError("MANIFEST 含未知 VersionEdit 标签")
                }
                guard cursor.pos > startPos else {
                    throw EngineError("MANIFEST 解析未推进")
                }
            }
        }
        guard sawNextFile, nextFile > 0 else {
            throw EngineError("MANIFEST 缺少 next_file")
        }
        return ManifestInfo(nextFile: nextFile, lastSequence: lastSequence, liveTables: live)
    }

    private static func readLogRecords(
        _ data: Data,
        handler: (Data) throws -> Void
    ) throws {
        var fragment: Data? = nil
        var pos = 0
        var recordCount = 0
        while pos < data.count {
            let blockRemaining = 32768 - (pos % 32768)
            if blockRemaining < 7 {
                // 块尾 padding 必须全零，非零即截断/损坏
                let padEnd = min(pos + blockRemaining, data.count)
                for i in pos..<padEnd where data[data.startIndex + i] != 0 {
                    throw EngineError("MANIFEST 块尾 padding 损坏")
                }
                pos += blockRemaining
                continue
            }
            if data.count - pos < 7 {
                // 尾部不足一条记录头：全零 padding 可接受，非零为截断
                for i in pos..<data.count where data[data.startIndex + i] != 0 {
                    throw EngineError("MANIFEST 尾部截断")
                }
                break
            }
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
            recordCount += 1
            guard recordCount <= maxLogRecords else {
                throw EngineError("MANIFEST 记录数超过上限")
            }
            // 分片状态机：MIDDLE/LAST 必须有 FIRST，FULL/FIRST 前不得有未完成分片
            switch type {
            case 1:
                guard fragment == nil else {
                    throw EngineError("MANIFEST 分片未完成")
                }
                try handler(payload)
            case 2:
                guard fragment == nil else {
                    throw EngineError("MANIFEST 分片未完成")
                }
                fragment = payload
            case 3:
                guard fragment != nil else {
                    throw EngineError("MANIFEST 分片缺少起始片")
                }
                fragment?.append(payload)
                guard (fragment?.count ?? 0) <= maxManifestBytes else {
                    throw EngineError("MANIFEST 分片过大")
                }
            case 4:
                guard var full = fragment else {
                    throw EngineError("MANIFEST 分片缺少起始片")
                }
                full.append(payload)
                guard full.count <= maxManifestBytes else {
                    throw EngineError("MANIFEST 分片过大")
                }
                fragment = nil
                try handler(full)
            default:
                throw EngineError("MANIFEST 记录类型异常 \(type)")
            }
        }
        // EOF 收尾：未完成分片不得静默忽略（防 nextFile/liveTables 缺项）
        guard fragment == nil else { throw EngineError("MANIFEST 分片未完成") }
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
