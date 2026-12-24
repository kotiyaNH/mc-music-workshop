import Foundation

/// 小端 NBT（Bedrock）写入：命令方块实体、结构、玩家记录共用。
/// 字符串超 65535 字节在 finish 时统一抛错，不产出坏文件。
final class WCNbtWriter {
    private(set) var buf: [UInt8] = []
    private var oversizedStringBytes: Int?

    init(capacity: Int = 8192) { buf.reserveCapacity(capacity) }

    func raw(_ bytes: [UInt8]) { buf.append(contentsOf: bytes) }
    func raw(_ data: Data) {
        // Data 逐字节 Sequence 追加在大块 raw 时明显慢，
        // 走连续内存整段拷贝
        data.withUnsafeBytes { rawBuf in
            if let base = rawBuf.baseAddress, rawBuf.count > 0 {
                buf.append(contentsOf: UnsafeBufferPointer(
                    start: base.assumingMemoryBound(to: UInt8.self),
                    count: rawBuf.count))
            }
        }
    }
    func byte(_ v: Int) { buf.append(UInt8(v & 0xFF)) }

    func shortLE(_ v: Int) {
        buf.append(UInt8(v & 0xFF))
        buf.append(UInt8((v >> 8) & 0xFF))
    }

    func intLE(_ v: Int) {
        let u = UInt32(bitPattern: Int32(truncatingIfNeeded: v))
        for i in 0..<4 { buf.append(UInt8((u >> UInt32(8 * i)) & 0xFF)) }
    }

    func longLE(_ v: Int64) {
        let u = UInt64(bitPattern: v)
        for i in 0..<8 { buf.append(UInt8((u >> UInt64(8 * i)) & 0xFF)) }
    }

    func name(_ s: String) {
        // 字段名逐块重复写十几万次：不分配 [UInt8] 副本，
        // 直接追加 utf8 视图
        let count = s.utf8.count
        if count > 0xFFFF, oversizedStringBytes == nil {
            oversizedStringBytes = count
        }
        shortLE(count)
        buf.append(contentsOf: s.utf8)
    }

    func floatLE(_ v: Float) {
        intLE(Int(Int32(bitPattern: v.bitPattern)))
    }

    func tByte(_ n: String, _ v: Int) { byte(1); name(n); byte(v) }
    func tShort(_ n: String, _ v: Int) { byte(2); name(n); shortLE(v) }
    func tInt(_ n: String, _ v: Int) { byte(3); name(n); intLE(v) }
    func tLong(_ n: String, _ v: Int64) { byte(4); name(n); longLE(v) }
    func tFloat(_ n: String, _ v: Float) { byte(5); name(n); floatLE(v) }
    func tStr(_ n: String, _ v: String) { byte(8); name(n); name(v) }

    func listStart(_ n: String, elemType: Int, count: Int) {
        byte(9); name(n); byte(elemType); intLE(count)
    }

    func tListStr(_ n: String, _ vals: [String]) {
        byte(9); name(n); byte(8); intLE(vals.count)
        for v in vals { name(v) }
    }

    func tListInt(_ n: String, _ vals: [Int]) {
        byte(9); name(n); byte(3); intLE(vals.count)
        for v in vals { intLE(v) }
    }

    func compoundStart(_ n: String) {
        byte(10)
        if n.isEmpty { shortLE(0) } else { name(n) }
    }

    func compoundEnd() { byte(0) }

    func finish() throws -> Data {
        if let oversized = oversizedStringBytes {
            throw WCError(
                "NBT 字符串过长（\(oversized) 字节，上限 65535 字节），"
                    + "已中止导出")
        }
        return Data(buf)
    }
}

/// 带类型 NBT 值（level.dat 解析后保类型/顺序回写用）。
indirect enum WCNbtValue {
    case byteVal(Int)
    case shortVal(Int)
    case intVal(Int)
    case longVal(Int64)
    case floatVal(UInt32)
    case doubleVal(UInt64)
    case byteArrayVal(Data)
    case str(String)
    case listVal(Int, [WCNbtValue])
    case compoundVal([(String, WCNbtValue)])
    case intArrayVal([Int])
    case longArrayVal([Int64])

    var intValue: Int? {
        switch self {
        case .byteVal(let v), .shortVal(let v), .intVal(let v):
            return v
        case .longVal(let v):
            return Int(exactly: v)
        default:
            return nil
        }
    }
}

/// 小端 NBT 读取：全部长度先验界再分配，深度/节点总量封顶，
/// EOF 与 End tag 严格区分，未知类型抛错。
final class WCNbtReader {
    private let data: [UInt8]
    private var pos = 0
    private var nodeCount = 0

    static let maxInputBytes = 256 * 1024 * 1024
    static let maxDepth = 64
    static let maxNodes = 8_000_000
    static let maxFieldsPerCompound = 1_000_000

    init(data: Data) { self.data = [UInt8](data) }

    private var remaining: Int { data.count - pos }

    private func checkInputSize() throws {
        guard data.count <= Self.maxInputBytes else {
            throw WCError("NBT 数据过大（超过 "
                + "\(Self.maxInputBytes / 1024 / 1024)MB）")
        }
    }

    private func countNode() throws {
        nodeCount += 1
        guard nodeCount <= Self.maxNodes else {
            throw WCError("NBT 节点数超过上限")
        }
    }

    private func require(_ n: Int) throws {
        guard n >= 0, pos >= 0, n <= remaining else {
            throw WCError("NBT 数据截断")
        }
    }

    private func checkedLength(_ len: Int,
                               minElementBytes: Int) throws -> Int {
        guard len >= 0 else { throw WCError("NBT 长度为负") }
        guard minElementBytes >= 1,
              len <= remaining / minElementBytes else {
            throw WCError("NBT 声明长度超过剩余数据")
        }
        guard len <= Self.maxNodes else {
            throw WCError("NBT 元素数超过上限")
        }
        return len
    }

    private static func minPayloadBytes(_ type: Int) -> Int? {
        switch type {
        case 1: return 1
        case 2: return 2
        case 3, 5: return 4
        case 4, 6: return 8
        case 7, 11, 12: return 4
        case 8: return 2
        case 9: return 5
        case 10: return 1
        default: return nil
        }
    }

    private func nextByte() throws -> Int {
        try require(1)
        defer { pos += 1 }
        return Int(data[pos])
    }

    private func readIntRaw() throws -> Int {
        try require(4)
        var v: UInt32 = 0
        for i in 0..<4 { v |= UInt32(data[pos + i]) << UInt32(8 * i) }
        pos += 4
        return Int(Int32(bitPattern: v))
    }

    private func readLongRaw() throws -> Int64 {
        try require(8)
        var v: UInt64 = 0
        for i in 0..<8 { v |= UInt64(data[pos + i]) << UInt64(8 * i) }
        pos += 8
        return Int64(bitPattern: v)
    }

    private func readName() throws -> String {
        try require(2)
        let len = Int(data[pos]) | (Int(data[pos + 1]) << 8)
        pos += 2
        try require(len)
        let s = String(decoding: data[pos..<(pos + len)], as: UTF8.self)
        pos += len
        return s
    }

    private func skipName() throws {
        try require(2)
        let len = Int(data[pos]) | (Int(data[pos + 1]) << 8)
        pos += 2
        try require(len)
        pos += len
    }

    // MARK: 结构回读校验（流式跳读，不建字典）

    /// 返回 (size 列表, block_position_data 条目数)。
    func scanStructure() throws -> (size: [Int], entityCount: Int) {
        try checkInputSize()
        guard try nextByte() == 10 else {
            throw WCError("NBT 根不是 compound")
        }
        _ = try readName()
        var sizeList: [Int] = []
        var entityCount = -1
        try scanFields(depth: 1) { name, type in
            switch name {
            case "size":
                guard type == 9 else { throw WCError("size 字段不是 list") }
                guard try self.nextByte() == 3 else {
                    throw WCError("size 元素不是 int")
                }
                let len = try self.checkedLength(
                    try self.readIntRaw(), minElementBytes: 4)
                guard len <= 16 else {
                    throw WCError("size 列表长度异常")
                }
                sizeList = try (0..<len).map { _ in
                    try self.readIntRaw()
                }
                return true
            case "structure":
                guard type == 10 else {
                    throw WCError("structure 字段不是 compound")
                }
                entityCount = try self.scanStructureBody(depth: 2)
                return true
            default:
                return false
            }
        }
        return (sizeList, entityCount)
    }

    /// 遍历 compound 字段；handler 返回 true 表示已消费载荷，
    /// false 则由本函数跳过。
    private func scanFields(
        depth: Int,
        handler: (String, Int) throws -> Bool
    ) throws {
        guard depth <= Self.maxDepth else {
            throw WCError("NBT 嵌套过深")
        }
        var fields = 0
        while true {
            let type = try nextByte()
            if type == 0 { break }
            guard Self.minPayloadBytes(type) != nil else {
                throw WCError("未知 NBT 类型 \(type)")
            }
            fields += 1
            guard fields <= Self.maxFieldsPerCompound else {
                throw WCError("NBT 字段数超过上限")
            }
            try countNode()
            let name = try readName()
            if try !handler(name, type) {
                try skipPayload(type, depth: depth)
            }
        }
    }

    private func scanStructureBody(depth: Int) throws -> Int {
        var entityCount = -1
        try scanFields(depth: depth) { name, type in
            guard name == "palette" else { return false }
            guard type == 10 else {
                throw WCError("palette 字段不是 compound")
            }
            entityCount = try self.scanPalette(depth: depth + 1)
            return true
        }
        return entityCount
    }

    private func scanPalette(depth: Int) throws -> Int {
        var entityCount = -1
        try scanFields(depth: depth) { name, type in
            guard name == "default" else { return false }
            guard type == 10 else {
                throw WCError("default 字段不是 compound")
            }
            entityCount = try self.scanPaletteDefault(depth: depth + 1)
            return true
        }
        return entityCount
    }

    private func scanPaletteDefault(depth: Int) throws -> Int {
        var entityCount = -1
        try scanFields(depth: depth) { name, type in
            guard name == "block_position_data" else { return false }
            guard type == 10 else {
                throw WCError("block_position_data 字段不是 compound")
            }
            entityCount = 0
            while true {
                let entryType = try self.nextByte()
                if entryType == 0 { break }
                guard entryType == 10 else {
                    throw WCError("block_position_data 条目不是 compound")
                }
                try self.countNode()
                _ = try self.readName()
                try self.skipPayload(entryType, depth: depth + 2)
                entityCount += 1
                guard entityCount <= Self.maxFieldsPerCompound else {
                    throw WCError("NBT 方块实体数超过上限")
                }
            }
            return true
        }
        return entityCount
    }

    private func skipPayload(_ type: Int, depth: Int) throws {
        guard depth <= Self.maxDepth else {
            throw WCError("NBT 嵌套过深")
        }
        try countNode()
        switch type {
        case 1:
            try require(1); pos += 1
        case 2:
            try require(2); pos += 2
        case 3, 5:
            try require(4); pos += 4
        case 4, 6:
            try require(8); pos += 8
        case 7:
            let len = try checkedLength(try readIntRaw(),
                                        minElementBytes: 1)
            pos += len
        case 8:
            try skipName()
        case 9:
            let elemType = try nextByte()
            let rawLen = try readIntRaw()
            guard rawLen >= 0 else { throw WCError("NBT list 长度为负") }
            if rawLen == 0 {
                guard elemType == 0
                        || Self.minPayloadBytes(elemType) != nil else {
                    throw WCError("未知 NBT 类型 \(elemType)")
                }
                return
            }
            guard let minBytes = Self.minPayloadBytes(elemType) else {
                throw WCError("未知 NBT 类型 \(elemType)")
            }
            let len = try checkedLength(rawLen,
                                        minElementBytes: minBytes)
            for _ in 0..<len {
                try skipPayload(elemType, depth: depth + 1)
            }
        case 10:
            try scanFields(depth: depth + 1) { _, _ in false }
        case 11:
            let len = try checkedLength(try readIntRaw(),
                                        minElementBytes: 4)
            pos += 4 * len
        case 12:
            let len = try checkedLength(try readIntRaw(),
                                        minElementBytes: 8)
            pos += 8 * len
        default:
            throw WCError("未知 NBT 类型 \(type)")
        }
    }

    // MARK: 带类型读取（level.dat 回写）

    func readTypedRootFields() throws -> [(String, WCNbtValue)] {
        try checkInputSize()
        guard try nextByte() == 10 else {
            throw WCError("NBT 根不是 compound")
        }
        _ = try readName()
        return try readTypedCompound(depth: 0)
    }

    /// 连续 compound 流（方块实体值）逐个读：EOF 返回
    /// nil，尾部全零 padding 也视为结束。
    func readNextTypedRootFields()
        throws -> [(String, WCNbtValue)]? {
        try checkInputSize()
        while pos < data.count, data[pos] == 0 { pos += 1 }
        guard pos < data.count else { return nil }
        return try readTypedRootFields()
    }

    private func readTypedCompound(
        depth: Int
    ) throws -> [(String, WCNbtValue)] {
        guard depth <= Self.maxDepth else {
            throw WCError("NBT 嵌套过深")
        }
        var fields: [(String, WCNbtValue)] = []
        while true {
            let type = try nextByte()
            if type == 0 { break }
            guard Self.minPayloadBytes(type) != nil else {
                throw WCError("未知 NBT 类型 \(type)")
            }
            guard fields.count < Self.maxFieldsPerCompound else {
                throw WCError("NBT 字段数超过上限")
            }
            let name = try readName()
            fields.append((name,
                           try readTypedPayload(type, depth: depth + 1)))
        }
        return fields
    }

    private func readTypedPayload(_ type: Int,
                                  depth: Int) throws -> WCNbtValue {
        guard depth <= Self.maxDepth else {
            throw WCError("NBT 嵌套过深")
        }
        try countNode()
        switch type {
        case 1:
            return .byteVal(Int(Int8(bitPattern: UInt8(try nextByte()))))
        case 2:
            try require(2)
            let v = Int(data[pos]) | (Int(data[pos + 1]) << 8)
            pos += 2
            return .shortVal(Int(Int16(bitPattern: UInt16(v))))
        case 3:
            return .intVal(try readIntRaw())
        case 4:
            return .longVal(try readLongRaw())
        case 5:
            return .floatVal(UInt32(bitPattern: Int32(try readIntRaw())))
        case 6:
            return .doubleVal(UInt64(bitPattern: try readLongRaw()))
        case 7:
            let len = try checkedLength(try readIntRaw(),
                                        minElementBytes: 1)
            let bytes = Data(data[pos..<(pos + len)])
            pos += len
            return .byteArrayVal(bytes)
        case 8:
            return .str(try readName())
        case 9:
            let elemType = try nextByte()
            let rawLen = try readIntRaw()
            guard rawLen >= 0 else { throw WCError("NBT list 长度为负") }
            if rawLen == 0 {
                guard elemType == 0
                        || Self.minPayloadBytes(elemType) != nil else {
                    throw WCError("未知 NBT 类型 \(elemType)")
                }
                return .listVal(elemType, [])
            }
            guard let minBytes = Self.minPayloadBytes(elemType) else {
                throw WCError("未知 NBT 类型 \(elemType)")
            }
            let len = try checkedLength(rawLen,
                                        minElementBytes: minBytes)
            var items: [WCNbtValue] = []
            items.reserveCapacity(len)
            for _ in 0..<len {
                items.append(try readTypedPayload(elemType,
                                                  depth: depth + 1))
            }
            return .listVal(elemType, items)
        case 10:
            return .compoundVal(try readTypedCompound(depth: depth))
        case 11:
            let len = try checkedLength(try readIntRaw(),
                                        minElementBytes: 4)
            var values: [Int] = []
            values.reserveCapacity(len)
            for _ in 0..<len { values.append(try readIntRaw()) }
            return .intArrayVal(values)
        case 12:
            let len = try checkedLength(try readIntRaw(),
                                        minElementBytes: 8)
            var values: [Int64] = []
            values.reserveCapacity(len)
            for _ in 0..<len { values.append(try readLongRaw()) }
            return .longArrayVal(values)
        default:
            throw WCError("未知 NBT 类型 \(type)")
        }
    }
}

/// 带类型 NBT 回写（level.dat）：保类型与字段顺序。
enum WCNbtTypedWriter {
    static func writeCompound(
        name: String, fields: [(String, WCNbtValue)]
    ) throws -> Data {
        let w = WCNbtWriter()
        w.compoundStart(name)
        try writeFields(w, fields, depth: 0)
        w.compoundEnd()
        return try w.finish()
    }

    private static func writeFields(
        _ w: WCNbtWriter, _ fields: [(String, WCNbtValue)], depth: Int
    ) throws {
        guard depth <= WCNbtReader.maxDepth else {
            throw WCError("NBT 嵌套过深")
        }
        for (name, value) in fields {
            w.byte(typeOf(value))
            w.name(name)
            try writePayload(w, value, depth: depth + 1)
        }
    }

    private static func typeOf(_ value: WCNbtValue) -> Int {
        switch value {
        case .byteVal: return 1
        case .shortVal: return 2
        case .intVal: return 3
        case .longVal: return 4
        case .floatVal: return 5
        case .doubleVal: return 6
        case .byteArrayVal: return 7
        case .str: return 8
        case .listVal: return 9
        case .compoundVal: return 10
        case .intArrayVal: return 11
        case .longArrayVal: return 12
        }
    }

    private static func writePayload(
        _ w: WCNbtWriter, _ value: WCNbtValue, depth: Int
    ) throws {
        guard depth <= WCNbtReader.maxDepth else {
            throw WCError("NBT 嵌套过深")
        }
        switch value {
        case .byteVal(let v):
            w.byte(v)
        case .shortVal(let v):
            w.shortLE(v)
        case .intVal(let v):
            w.intLE(v)
        case .longVal(let v):
            w.longLE(v)
        case .floatVal(let bits):
            w.intLE(Int(Int32(bitPattern: bits)))
        case .doubleVal(let bits):
            w.longLE(Int64(bitPattern: bits))
        case .byteArrayVal(let bytes):
            guard bytes.count <= Int(Int32.max) else {
                throw WCError("NBT byte 数组过长")
            }
            w.intLE(bytes.count)
            w.raw(bytes)
        case .str(let s):
            w.name(s)
        case .listVal(let elemType, let items):
            guard (0...12).contains(elemType),
                  items.allSatisfy({ typeOf($0) == elemType }) else {
                throw WCError("NBT list 元素类型不一致")
            }
            w.byte(elemType)
            w.intLE(items.count)
            for item in items {
                try writePayload(w, item, depth: depth + 1)
            }
        case .compoundVal(let fields):
            try writeFields(w, fields, depth: depth)
            w.compoundEnd()
        case .intArrayVal(let values):
            w.intLE(values.count)
            for v in values { w.intLE(v) }
        case .longArrayVal(let values):
            w.intLE(values.count)
            for v in values { w.longLE(v) }
        }
    }
}

// MARK: - 原始字节跨度扫描（玩家背包拼接，未知字段字节级保留）

struct WCRawNbtField {
    var name: String
    var type: Int
    var start: Int
    var payloadStart: Int
    var end: Int
}

struct WCRawNbtScanner {
    struct Failure: Error {}

    let data: [UInt8]
    var pos = 0

    mutating func readByte() throws -> Int {
        guard pos < data.count else { throw Failure() }
        defer { pos += 1 }
        return Int(data[pos])
    }

    mutating func readShortLength() throws -> Int {
        guard pos + 2 <= data.count else { throw Failure() }
        let value = Int(data[pos]) | (Int(data[pos + 1]) << 8)
        pos += 2
        return value
    }

    mutating func readInt32() throws -> Int {
        guard pos + 4 <= data.count else { throw Failure() }
        var value: UInt32 = 0
        for i in 0..<4 {
            value |= UInt32(data[pos + i]) << UInt32(8 * i)
        }
        pos += 4
        return Int(Int32(bitPattern: value))
    }

    mutating func skipBytes(_ count: Int) throws {
        guard count >= 0, pos + count <= data.count else {
            throw Failure()
        }
        pos += count
    }

    mutating func readName() throws -> String {
        let length = try readShortLength()
        guard pos + length <= data.count else { throw Failure() }
        let name = String(decoding: data[pos..<(pos + length)],
                          as: UTF8.self)
        pos += length
        return name
    }

    mutating func skipPayload(_ type: Int, fieldName: String?,
                              depth: Int) throws {
        guard depth <= 64 else { throw Failure() }
        switch type {
        case 1:
            try skipBytes(1)
        case 2:
            try skipBytes(2)
        case 3, 5:
            try skipBytes(4)
        case 4, 6:
            try skipBytes(8)
        case 7:
            try skipBytes(try readInt32())
        case 8:
            // 真实存档 scriptData 是 type8 但 int32 长度，
            // 其余字符串是 short 长度。
            let length = fieldName == "scriptData"
                ? try readInt32() : try readShortLength()
            try skipBytes(length)
        case 9:
            let elemType = try readByte()
            let length = try readInt32()
            guard length >= 0, length <= data.count else {
                throw Failure()
            }
            for _ in 0..<length {
                try skipPayload(elemType, fieldName: nil,
                                depth: depth + 1)
            }
        case 10:
            while true {
                let fieldType = try readByte()
                if fieldType == 0 { break }
                let name = try readName()
                try skipPayload(fieldType, fieldName: name,
                                depth: depth + 1)
            }
        case 11:
            let length = try readInt32()
            guard length >= 0, length <= (data.count - pos) / 4 else {
                throw Failure()
            }
            pos += 4 * length
        case 12:
            let length = try readInt32()
            guard length >= 0, length <= (data.count - pos) / 8 else {
                throw Failure()
            }
            pos += 8 * length
        default:
            throw Failure()
        }
    }

    /// 读 compound 载荷字段跨度（pos 停在结束符之后）。
    mutating func readCompoundFields(
        depth: Int
    ) throws -> [WCRawNbtField] {
        var fields: [WCRawNbtField] = []
        while true {
            let start = pos
            let type = try readByte()
            if type == 0 { break }
            let name = try readName()
            let payloadStart = pos
            try skipPayload(type, fieldName: name, depth: depth)
            fields.append(WCRawNbtField(
                name: name, type: type, start: start,
                payloadStart: payloadStart, end: pos))
        }
        return fields
    }
}
