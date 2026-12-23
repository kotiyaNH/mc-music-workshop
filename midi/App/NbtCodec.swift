import Foundation
// 模块化拆分：自 MusicExporter.swift 纯搬移，入口与逻辑不变。
// 26.4.6 安全加固（审计7-C P0-1..4/P1-1,6..9）：所有长度先验界再分配，
// EOF 与 End 区分、未知类型抛错、递归深度与节点总量上限，失败抛 EngineError。

// MARK: - 小端 NBT 读取（回读校验 / level.dat 回写用）

/// 带类型 NBT 值（level.dat 解析后原样回写用，保类型与顺序）。
/// byteVal/shortVal 为有符号语义（-128..127 / -32768..32767），回写掩码保字节。
indirect enum NbtValue {
    case byteVal(Int)
    case shortVal(Int)
    case intVal(Int)
    case longVal(Int64)
    case floatVal(UInt32)   // 原始位模式
    case doubleVal(UInt64)  // 原始位模式
    case byteArrayVal(Data)
    case str(String)
    case listVal(Int, [NbtValue])
    case compoundVal([(String, NbtValue)])
    case intArrayVal([Int])
    case longArrayVal([Int64])
}

final class NbtReader {
    private let data: [UInt8]
    private var pos = 0
    private var nodeCount = 0

    /// 输入/产出上限：结构 NBT 可达数十 MB，256MB 足够且防 OOM；
    /// 节点总量封顶防小文件展开成巨型对象图（每节点至少占 1 字节输入）。
    static let maxInputBytes = 256 * 1024 * 1024
    static let maxDepth = 64
    static let maxNodes = 8_000_000
    static let maxFieldsPerCompound = 1_000_000

    init(data: Data) { self.data = [UInt8](data) }

    private var remaining: Int { data.count - pos }

    private func checkInputSize() throws {
        guard data.count <= Self.maxInputBytes else {
            throw EngineError("NBT 数据过大（超过 \(Self.maxInputBytes / 1024 / 1024)MB）")
        }
    }

    private func countNode() throws {
        nodeCount += 1
        guard nodeCount <= Self.maxNodes else {
            throw EngineError("NBT 节点数超过上限")
        }
    }

    private func require(_ n: Int) throws {
        guard n >= 0, pos >= 0, n <= remaining else {
            throw EngineError("NBT 数据截断")
        }
    }

    /// 校验声明长度：非负、且按最小元素尺寸算不超过剩余字节，才允许分配/循环。
    private func checkedLength(_ len: Int, minElementBytes: Int) throws -> Int {
        guard len >= 0 else { throw EngineError("NBT 长度为负") }
        guard minElementBytes >= 1, len <= remaining / minElementBytes else {
            throw EngineError("NBT 声明长度超过剩余数据")
        }
        guard len <= Self.maxNodes else { throw EngineError("NBT 元素数超过上限") }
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

    /// 流式扫描结构 NBT：返回 (size 列表, block_position_data 条目数)。
    func scanStructure() throws -> ([Int], Int) {
        try checkInputSize()
        let type = try nextByte()
        guard type == 10 else { throw EngineError("NBT 根不是 compound") }
        _ = try readName()
        var sizeList: [Int] = []
        var entityCount = -1
        var fields = 0
        while true {
            let fieldType = try nextByte()
            if fieldType == 0 { break }
            guard Self.minPayloadBytes(fieldType) != nil else {
                throw EngineError("未知 NBT 类型 \(fieldType)")
            }
            fields += 1
            guard fields <= Self.maxFieldsPerCompound else {
                throw EngineError("NBT 字段数超过上限")
            }
            try countNode()
            switch try readName() {
            case "size":
                guard fieldType == 9 else { throw EngineError("size 字段不是 list") }
                let elemType = try nextByte()
                guard elemType == 3 else { throw EngineError("size 元素不是 int") }
                let len = try checkedLength(try readIntRaw(), minElementBytes: 4)
                guard len <= 16 else { throw EngineError("size 列表长度异常") }
                sizeList = try (0..<len).map { _ in try readIntRaw() }
            case "structure":
                guard fieldType == 10 else { throw EngineError("structure 字段不是 compound") }
                entityCount = try scanStructureBody(depth: 1)
            default:
                try skipPayload(fieldType, depth: 1)
            }
        }
        return (sizeList, entityCount)
    }

    private func scanStructureBody(depth: Int) throws -> Int {
        guard depth <= Self.maxDepth else { throw EngineError("NBT 嵌套过深") }
        var entityCount = -1
        var fields = 0
        while true {
            let fieldType = try nextByte()
            if fieldType == 0 { break }
            guard Self.minPayloadBytes(fieldType) != nil else {
                throw EngineError("未知 NBT 类型 \(fieldType)")
            }
            fields += 1
            guard fields <= Self.maxFieldsPerCompound else {
                throw EngineError("NBT 字段数超过上限")
            }
            try countNode()
            let name = try readName()
            if name == "palette" {
                guard fieldType == 10 else { throw EngineError("palette 字段不是 compound") }
                entityCount = try scanPalette(depth: depth + 1)
            } else {
                try skipPayload(fieldType, depth: depth + 1)
            }
        }
        return entityCount
    }

    private func scanPalette(depth: Int) throws -> Int {
        guard depth <= Self.maxDepth else { throw EngineError("NBT 嵌套过深") }
        var entityCount = -1
        var fields = 0
        while true {
            let fieldType = try nextByte()
            if fieldType == 0 { break }
            guard Self.minPayloadBytes(fieldType) != nil else {
                throw EngineError("未知 NBT 类型 \(fieldType)")
            }
            fields += 1
            guard fields <= Self.maxFieldsPerCompound else {
                throw EngineError("NBT 字段数超过上限")
            }
            try countNode()
            let name = try readName()
            if name == "default" {
                guard fieldType == 10 else { throw EngineError("default 字段不是 compound") }
                entityCount = try scanPaletteDefault(depth: depth + 1)
            } else {
                try skipPayload(fieldType, depth: depth + 1)
            }
        }
        return entityCount
    }

    private func scanPaletteDefault(depth: Int) throws -> Int {
        guard depth <= Self.maxDepth else { throw EngineError("NBT 嵌套过深") }
        var entityCount = -1
        var fields = 0
        while true {
            let fieldType = try nextByte()
            if fieldType == 0 { break }
            guard Self.minPayloadBytes(fieldType) != nil else {
                throw EngineError("未知 NBT 类型 \(fieldType)")
            }
            fields += 1
            guard fields <= Self.maxFieldsPerCompound else {
                throw EngineError("NBT 字段数超过上限")
            }
            try countNode()
            let name = try readName()
            if name == "block_position_data" {
                guard fieldType == 10 else {
                    throw EngineError("block_position_data 字段不是 compound")
                }
                entityCount = 0
                while true {
                    let entryType = try nextByte()
                    if entryType == 0 { break }
                    guard entryType == 10 else {
                        throw EngineError("block_position_data 条目不是 compound")
                    }
                    try countNode()
                    _ = try readName()
                    try skipPayload(entryType, depth: depth + 2)
                    entityCount += 1
                    guard entityCount <= Self.maxFieldsPerCompound else {
                        throw EngineError("NBT 方块实体数超过上限")
                    }
                }
            } else {
                try skipPayload(fieldType, depth: depth + 1)
            }
        }
        return entityCount
    }

    /// EOF 抛错，与 End tag(0) 明确区分（旧版 EOF 返回 0 静默当结束）。
    private func nextByte() throws -> Int {
        try require(1)
        defer { pos += 1 }
        return Int(data[pos])
    }

    private func readIntRaw() throws -> Int {
        try require(4)
        var v: UInt32 = 0
        for i in 0..<4 {
            v |= UInt32(data[pos + i]) << UInt32(8 * i)
        }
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

    private func skipName() throws {
        try require(2)
        let len = Int(data[pos]) | (Int(data[pos + 1]) << 8)
        pos += 2
        try require(len)
        pos += len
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

    private func skipPayload(_ type: Int, depth: Int) throws {
        guard depth <= Self.maxDepth else { throw EngineError("NBT 嵌套过深") }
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
            let len = try checkedLength(try readIntRaw(), minElementBytes: 1)
            pos += len
        case 8:
            try skipName()
        case 9:
            let elemType = try nextByte()
            let rawLen = try readIntRaw()
            guard rawLen >= 0 else { throw EngineError("NBT list 长度为负") }
            if rawLen == 0 {
                guard elemType == 0 || Self.minPayloadBytes(elemType) != nil else {
                    throw EngineError("未知 NBT 类型 \(elemType)")
                }
                return
            }
            guard let minBytes = Self.minPayloadBytes(elemType) else {
                throw EngineError("未知 NBT 类型 \(elemType)")
            }
            let len = try checkedLength(rawLen, minElementBytes: minBytes)
            for _ in 0..<len { try skipPayload(elemType, depth: depth + 1) }
        case 10:
            var fields = 0
            while true {
                let fieldType = try nextByte()
                if fieldType == 0 { break }
                guard Self.minPayloadBytes(fieldType) != nil else {
                    throw EngineError("未知 NBT 类型 \(fieldType)")
                }
                fields += 1
                guard fields <= Self.maxFieldsPerCompound else {
                    throw EngineError("NBT 字段数超过上限")
                }
                try skipName()
                try skipPayload(fieldType, depth: depth + 1)
            }
        case 11:
            let len = try checkedLength(try readIntRaw(), minElementBytes: 4)
            pos += 4 * len
        case 12:
            let len = try checkedLength(try readIntRaw(), minElementBytes: 8)
            pos += 8 * len
        default:
            throw EngineError("未知 NBT 类型 \(type)")
        }
    }

    /// 带类型读取根 compound 字段（level.dat 回写用）。
    func readTypedRootFields() throws -> [(String, NbtValue)] {
        try checkInputSize()
        let type = try nextByte()
        guard type == 10 else { throw EngineError("NBT 根不是 compound") }
        _ = try readName()
        return try readTypedCompound(depth: 0)
    }

    private func readTypedCompound(depth: Int) throws -> [(String, NbtValue)] {
        guard depth <= Self.maxDepth else { throw EngineError("NBT 嵌套过深") }
        var fields: [(String, NbtValue)] = []
        while true {
            let type = try nextByte()
            if type == 0 { break }
            guard Self.minPayloadBytes(type) != nil else {
                throw EngineError("未知 NBT 类型 \(type)")
            }
            guard fields.count < Self.maxFieldsPerCompound else {
                throw EngineError("NBT 字段数超过上限")
            }
            let fieldName = try readName()
            fields.append((fieldName, try readTypedPayload(type, depth: depth + 1)))
        }
        return fields
    }

    private func readTypedPayload(_ type: Int, depth: Int) throws -> NbtValue {
        guard depth <= Self.maxDepth else { throw EngineError("NBT 嵌套过深") }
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
            let bits = UInt32(bitPattern: Int32(try readIntRaw()))
            return .floatVal(bits)
        case 6:
            let bits = UInt64(bitPattern: try readLongRaw())
            return .doubleVal(bits)
        case 7:
            let len = try checkedLength(try readIntRaw(), minElementBytes: 1)
            let bytes = Data(data[pos..<(pos + len)])
            pos += len
            return .byteArrayVal(bytes)
        case 8:
            return .str(try readName())
        case 9:
            let elemType = try nextByte()
            let rawLen = try readIntRaw()
            guard rawLen >= 0 else { throw EngineError("NBT list 长度为负") }
            if rawLen == 0 {
                guard elemType == 0 || Self.minPayloadBytes(elemType) != nil else {
                    throw EngineError("未知 NBT 类型 \(elemType)")
                }
                return .listVal(elemType, [])
            }
            guard let minBytes = Self.minPayloadBytes(elemType) else {
                throw EngineError("未知 NBT 类型 \(elemType)")
            }
            // 先验界（长度非负且 ≤ 剩余字节/最小元素尺寸）再 reserveCapacity
            let len = try checkedLength(rawLen, minElementBytes: minBytes)
            var items: [NbtValue] = []
            items.reserveCapacity(len)
            for _ in 0..<len {
                items.append(try readTypedPayload(elemType, depth: depth + 1))
            }
            return .listVal(elemType, items)
        case 10:
            return .compoundVal(try readTypedCompound(depth: depth))
        case 11:
            let len = try checkedLength(try readIntRaw(), minElementBytes: 4)
            var values: [Int] = []
            values.reserveCapacity(len)
            for _ in 0..<len { values.append(try readIntRaw()) }
            return .intArrayVal(values)
        case 12:
            let len = try checkedLength(try readIntRaw(), minElementBytes: 8)
            var values: [Int64] = []
            values.reserveCapacity(len)
            for _ in 0..<len { values.append(try readLongRaw()) }
            return .longArrayVal(values)
        default:
            throw EngineError("未知 NBT 类型 \(type)")
        }
    }
}

enum NbtTypedWriter {
    static func writeCompound(name: String, fields: [(String, NbtValue)]) -> Data {
        var out = Data()
        out.append(10)
        writeName(&out, name)
        writeFields(&out, fields, depth: 0)
        out.append(0)
        return out
    }

    /// 名字/字符串超 65535 字节时按 UTF-8 边界截断，长度前缀与实际字节一致
    /// （签名非 throwing，截断保流合法而非写坏长度）。
    private static func writeName(_ out: inout Data, _ name: String) {
        var bytes = [UInt8](name.utf8)
        if bytes.count > 65535 {
            bytes = Array(bytes.prefix(65535))
            // 去掉尾部不完整 UTF-8 序列（续字节或缺续字节的引导字节）
            var cont = 0
            while cont < bytes.count, cont < 3,
                  bytes[bytes.count - 1 - cont] & 0xC0 == 0x80 { cont += 1 }
            if cont < bytes.count {
                let lead = bytes[bytes.count - 1 - cont]
                let need = lead >= 0xF0 ? 3 : lead >= 0xE0 ? 2 : lead >= 0xC0 ? 1 : 0
                if cont < need { bytes.removeLast(cont + 1) }
            }
        }
        out.append(UInt8(bytes.count & 0xFF))
        out.append(UInt8((bytes.count >> 8) & 0xFF))
        out.append(contentsOf: bytes)
    }

    private static func writeFields(
        _ out: inout Data, _ fields: [(String, NbtValue)], depth: Int
    ) {
        guard depth <= NbtReader.maxDepth else { return }
        for (fieldName, value) in fields {
            out.append(UInt8(typeOf(value)))
            writeName(&out, fieldName)
            writePayload(&out, value, depth: depth + 1)
        }
    }

    private static func typeOf(_ value: NbtValue) -> Int {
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

    private static func writeIntLE(_ out: inout Data, _ v: Int) {
        let u = UInt32(bitPattern: Int32(truncatingIfNeeded: v))
        for i in 0..<4 { out.append(UInt8((u >> UInt32(8 * i)) & 0xFF)) }
    }

    private static func writeLongLE(_ out: inout Data, _ v: Int64) {
        let u = UInt64(bitPattern: v)
        for i in 0..<8 { out.append(UInt8((u >> UInt64(8 * i)) & 0xFF)) }
    }

    private static func writePayload(_ out: inout Data, _ value: NbtValue, depth: Int) {
        switch value {
        case .byteVal(let v):
            out.append(UInt8(v & 0xFF))
        case .shortVal(let v):
            out.append(UInt8(v & 0xFF))
            out.append(UInt8((v >> 8) & 0xFF))
        case .intVal(let v):
            writeIntLE(&out, v)
        case .longVal(let v):
            writeLongLE(&out, v)
        case .floatVal(let bits):
            writeIntLE(&out, Int(Int32(bitPattern: bits)))
        case .doubleVal(let bits):
            writeLongLE(&out, Int64(bitPattern: bits))
        case .byteArrayVal(let bytes):
            writeIntLE(&out, min(bytes.count, Int(Int32.max)))
            out.append(bytes.prefix(Int(Int32.max)))
        case .str(let s):
            writeName(&out, s)
        case .listVal(let elemType, let items):
            // elemType 钳制 0..12；与元素实际类型不一致时写空表保流合法
            let clamped = min(max(elemType, 0), 12)
            let consistent = items.allSatisfy { typeOf($0) == clamped }
                && depth <= NbtReader.maxDepth
            out.append(UInt8(clamped))
            if consistent {
                writeIntLE(&out, min(items.count, Int(Int32.max)))
                for item in items { writePayload(&out, item, depth: depth + 1) }
            } else {
                writeIntLE(&out, 0)
            }
        case .compoundVal(let fields):
            if depth <= NbtReader.maxDepth {
                writeFields(&out, fields, depth: depth)
            }
            out.append(0)
        case .intArrayVal(let values):
            writeIntLE(&out, min(values.count, Int(Int32.max)))
            for v in values.prefix(Int(Int32.max)) { writeIntLE(&out, v) }
        case .longArrayVal(let values):
            writeIntLE(&out, min(values.count, Int(Int32.max)))
            for v in values.prefix(Int(Int32.max)) { writeLongLE(&out, v) }
        }
    }
}
