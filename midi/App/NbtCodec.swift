import Foundation
// 模块化拆分：自 MusicExporter.swift 纯搬移，入口与逻辑不变。

// MARK: - 小端 NBT 读取（回读校验 / level.dat 回写用）

/// 带类型 NBT 值（level.dat 解析后原样回写用，保类型与顺序）。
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

    init(data: Data) { self.data = [UInt8](data) }

    /// 流式扫描结构 NBT：返回 (size 列表, block_position_data 条目数)。
    func scanStructure() throws -> ([Int], Int) {
        let type = nextByte()
        guard type == 10 else { throw EngineError("NBT 根不是 compound") }
        _ = readName()
        var sizeList: [Int] = []
        var entityCount = -1
        while true {
            let fieldType = nextByte()
            if fieldType == 0 { break }
            switch readName() {
            case "size":
                let elemType = nextByte()
                let len = readIntRaw()
                sizeList = try (0..<len).map { _ in
                    guard elemType == 3 else {
                        throw EngineError("size 元素不是 int")
                    }
                    return readIntRaw()
                }
            case "structure":
                entityCount = scanStructureBody()
            default:
                skipPayload(fieldType)
            }
        }
        return (sizeList, entityCount)
    }

    private func scanStructureBody() -> Int {
        var entityCount = -1
        while true {
            let fieldType = nextByte()
            if fieldType == 0 { break }
            if readName() == "palette" {
                while true {
                    let paletteType = nextByte()
                    if paletteType == 0 { break }
                    if readName() == "default" {
                        while true {
                            let defaultType = nextByte()
                            if defaultType == 0 { break }
                            if readName() == "block_position_data" {
                                entityCount = 0
                                while true {
                                    let entryType = nextByte()
                                    if entryType == 0 { break }
                                    _ = readName()
                                    skipPayload(entryType)
                                    entityCount += 1
                                }
                            } else {
                                skipPayload(defaultType)
                            }
                        }
                    } else {
                        skipPayload(paletteType)
                    }
                }
            } else {
                skipPayload(fieldType)
            }
        }
        return entityCount
    }

    private func nextByte() -> Int {
        guard pos < data.count else { return 0 }
        defer { pos += 1 }
        return Int(data[pos])
    }

    private func readIntRaw() -> Int {
        var v: UInt32 = 0
        for i in 0..<4 where pos + i < data.count {
            v |= UInt32(data[pos + i]) << UInt32(8 * i)
        }
        pos += 4
        return Int(Int32(bitPattern: v))
    }

    private func readIntRawAt(_ offset: Int) -> Int {
        var v: UInt32 = 0
        for i in 0..<4 where offset + i < data.count {
            v |= UInt32(data[offset + i]) << UInt32(8 * i)
        }
        return Int(Int32(bitPattern: v))
    }

    private func skipName() {
        guard pos + 2 <= data.count else { pos = data.count; return }
        let len = Int(data[pos]) | (Int(data[pos + 1]) << 8)
        pos += 2 + len
    }

    private func readName() -> String {
        guard pos + 2 <= data.count else { pos = data.count; return "" }
        let len = Int(data[pos]) | (Int(data[pos + 1]) << 8)
        pos += 2
        let end = min(pos + len, data.count)
        let s = String(decoding: data[pos..<end], as: UTF8.self)
        pos += len
        return s
    }

    private func skipPayload(_ type: Int) {
        switch type {
        case 1: pos += 1
        case 2: pos += 2
        case 3, 5: pos += 4
        case 4, 6: pos += 8
        case 7: pos += 4 + readIntRawAt(pos)
        case 8: skipName()
        case 9:
            let elemType = nextByte()
            let len = readIntRaw()
            for _ in 0..<len { skipPayload(elemType) }
        case 10:
            while true {
                let fieldType = nextByte()
                if fieldType == 0 { break }
                skipName()
                skipPayload(fieldType)
            }
        case 11: pos += 4 + 4 * readIntRawAt(pos)
        case 12: pos += 4 + 8 * readIntRawAt(pos)
        default: pos = data.count
        }
    }

    /// 带类型读取根 compound 字段（level.dat 回写用）。
    func readTypedRootFields() throws -> [(String, NbtValue)] {
        let type = nextByte()
        guard type == 10 else { throw EngineError("NBT 根不是 compound") }
        _ = readName()
        return try readTypedCompound()
    }

    private func readTypedCompound() throws -> [(String, NbtValue)] {
        var fields: [(String, NbtValue)] = []
        while true {
            let type = nextByte()
            if type == 0 { break }
            let fieldName = readName()
            fields.append((fieldName, try readTypedPayload(type)))
        }
        return fields
    }

    private func readTypedPayload(_ type: Int) throws -> NbtValue {
        switch type {
        case 1:
            return .byteVal(nextByte())
        case 2:
            let v = Int(data[pos]) | (Int(data[pos + 1]) << 8)
            pos += 2
            return .shortVal(v)
        case 3:
            return .intVal(readIntRaw())
        case 4:
            var v: UInt64 = 0
            for i in 0..<8 { v |= UInt64(data[pos + i]) << UInt64(8 * i) }
            pos += 8
            return .longVal(Int64(bitPattern: v))
        case 5:
            let bits = UInt32(bitPattern: Int32(readIntRaw()))
            return .floatVal(bits)
        case 6:
            var bits: UInt64 = 0
            for i in 0..<8 { bits |= UInt64(data[pos + i]) << UInt64(8 * i) }
            pos += 8
            return .doubleVal(bits)
        case 7:
            let len = readIntRaw()
            let bytes = Data(data[pos..<min(pos + len, data.count)])
            pos += len
            return .byteArrayVal(bytes)
        case 8:
            return .str(readName())
        case 9:
            let elemType = nextByte()
            let len = readIntRaw()
            var items: [NbtValue] = []
            items.reserveCapacity(max(len, 0))
            for _ in 0..<len { items.append(try readTypedPayload(elemType)) }
            return .listVal(elemType, items)
        case 10:
            return .compoundVal(try readTypedCompound())
        case 11:
            let len = readIntRaw()
            return .intArrayVal((0..<len).map { _ in readIntRaw() })
        case 12:
            let len = readIntRaw()
            var values: [Int64] = []
            for _ in 0..<len {
                if case .longVal(let v) = try readTypedPayload(4) {
                    values.append(v)
                }
            }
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
        writeFields(&out, fields)
        out.append(0)
        return out
    }

    private static func writeName(_ out: inout Data, _ name: String) {
        let bytes = [UInt8](name.utf8)
        out.append(UInt8(bytes.count & 0xFF))
        out.append(UInt8((bytes.count >> 8) & 0xFF))
        out.append(contentsOf: bytes)
    }

    private static func writeFields(_ out: inout Data, _ fields: [(String, NbtValue)]) {
        for (fieldName, value) in fields {
            out.append(UInt8(typeOf(value)))
            writeName(&out, fieldName)
            writePayload(&out, value)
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

    private static func writePayload(_ out: inout Data, _ value: NbtValue) {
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
            writeIntLE(&out, bytes.count)
            out.append(bytes)
        case .str(let s):
            writeName(&out, s)
        case .listVal(let elemType, let items):
            out.append(UInt8(elemType & 0xFF))
            writeIntLE(&out, items.count)
            for item in items { writePayload(&out, item) }
        case .compoundVal(let fields):
            writeFields(&out, fields)
            out.append(0)
        case .intArrayVal(let values):
            writeIntLE(&out, values.count)
            for v in values { writeIntLE(&out, v) }
        case .longArrayVal(let values):
            writeIntLE(&out, values.count)
            for v in values { writeLongLE(&out, v) }
        }
    }
}
