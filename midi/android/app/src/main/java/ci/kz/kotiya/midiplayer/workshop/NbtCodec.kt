package ci.kz.kotiya.midiplayer.workshop

import java.io.BufferedOutputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.util.Locale
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import kotlin.math.min
import kotlin.math.round
import kotlin.math.sqrt
// 模块化拆分：自 MusicExporter.kt 纯搬移，入口与逻辑不变。

/** 极简小端 NBT 读取（回读校验用）。 */
internal class NbtReader(private val data: ByteArray) {
    private var pos = 0

    fun readRoot(): Map<String, Any?> {
        val type = data[pos++].toInt()
        require(type == 10) { "NBT 根不是 compound" }
        readName()
        return readCompound()
    }

    /**
     * 流式扫描结构 NBT：返回 (size 列表, block_position_data 条目数)。
     * 只沿 structure/palette/default/block_position_data 路径走，其余跳读，
     * 不为每个方块实体建 Map（旧版回读 2.4 万实体建嵌套 Map 很慢）。
     */
    fun scanStructure(): Pair<List<Int>, Int> {
        val type = data[pos++].toInt()
        require(type == 10) { "NBT 根不是 compound" }
        readName()
        var sizeList = emptyList<Int>()
        var entityCount = -1
        while (true) {
            val fieldType = data[pos++].toInt()
            if (fieldType == 0) break
            when (readName()) {
                "size" -> {
                    val elemType = data[pos++].toInt()
                    val len = readIntRaw()
                    sizeList = List(len) {
                        require(elemType == 3) { "size 元素不是 int" }
                        readIntRaw()
                    }
                }
                "structure" -> entityCount = scanStructureBody()
                else -> skipPayload(fieldType)
            }
        }
        return sizeList to entityCount
    }

    private fun scanStructureBody(): Int {
        var entityCount = -1
        while (true) {
            val fieldType = data[pos++].toInt()
            if (fieldType == 0) break
            if (readName() == "palette") {
                while (true) {
                    val paletteType = data[pos++].toInt()
                    if (paletteType == 0) break
                    if (readName() == "default") {
                        while (true) {
                            val defaultType = data[pos++].toInt()
                            if (defaultType == 0) break
                            if (readName() == "block_position_data") {
                                entityCount = 0
                                while (true) {
                                    val entryType = data[pos++].toInt()
                                    if (entryType == 0) break
                                    readName()
                                    skipPayload(entryType)
                                    entityCount++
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

    private fun readIntRaw(): Int {
        var v = 0
        for (i in 0..3) v = v or ((data[pos + i].toInt() and 0xFF) shl (8 * i))
        pos += 4
        return v
    }

    private fun skipName() {
        val len = (data[pos].toInt() and 0xFF) or ((data[pos + 1].toInt() and 0xFF) shl 8)
        pos += 2 + len
    }

    private fun skipPayload(type: Int) {
        when (type) {
            1 -> pos += 1
            2 -> pos += 2
            3, 5 -> pos += 4
            4, 6 -> pos += 8
            7 -> pos += 4 + readIntRawAt(pos)
            8 -> skipName()
            9 -> {
                val elemType = data[pos++].toInt()
                val len = readIntRaw()
                repeat(len) { skipPayload(elemType) }
            }
            10 -> {
                while (true) {
                    val fieldType = data[pos++].toInt()
                    if (fieldType == 0) break
                    skipName()
                    skipPayload(fieldType)
                }
            }
            11 -> pos += 4 + 4 * readIntRawAt(pos)
            12 -> pos += 4 + 8 * readIntRawAt(pos)
            else -> throw IllegalArgumentException("未知 NBT 类型 $type")
        }
    }

    private fun readIntRawAt(offset: Int): Int {
        var v = 0
        for (i in 0..3) v = v or ((data[offset + i].toInt() and 0xFF) shl (8 * i))
        return v
    }

    private fun readName(): String {
        val len = (data[pos].toInt() and 0xFF) or ((data[pos + 1].toInt() and 0xFF) shl 8)
        pos += 2
        val s = String(data, pos, len, Charsets.UTF_8)
        pos += len
        return s
    }

    private fun readCompound(): Map<String, Any?> {
        val map = LinkedHashMap<String, Any?>()
        while (true) {
            val type = data[pos++].toInt()
            if (type == 0) break
            val name = readName()
            map[name] = readPayload(type)
        }
        return map
    }

    private fun readPayload(type: Int): Any? = when (type) {
        1 -> data[pos++].toInt()
        2 -> {
            val v = (data[pos].toInt() and 0xFF) or ((data[pos + 1].toInt() and 0xFF) shl 8)
            pos += 2; v
        }
        3 -> {
            var v = 0
            for (i in 0..3) v = v or ((data[pos + i].toInt() and 0xFF) shl (8 * i))
            pos += 4; v
        }
        4 -> {
            var v = 0L
            for (i in 0..7) v = v or ((data[pos + i].toLong() and 0xFF) shl (8 * i))
            pos += 8; v
        }
        5 -> { pos += 4; 0f }
        6 -> { pos += 8; 0.0 }
        7 -> {
            val len = readPayload(3) as Int
            val b = data.copyOfRange(pos, pos + len); pos += len; b
        }
        8 -> readName()
        9 -> {
            val elemType = data[pos++].toInt()
            val len = readPayload(3) as Int
            List(len) { readPayload(elemType) }
        }
        10 -> readCompound()
        11 -> {
            val len = readPayload(3) as Int
            List(len) { readPayload(3) }
        }
        12 -> {
            val len = readPayload(3) as Int
            List(len) { readPayload(4) }
        }
        else -> throw IllegalArgumentException("未知 NBT 类型 $type")
    }

    /** 带类型读取根 compound 字段（level.dat 回写用）。 */
    fun readTypedRootFields(): LinkedHashMap<String, NbtValue> {
        val type = data[pos++].toInt()
        require(type == 10) { "NBT 根不是 compound" }
        readName()
        return readTypedCompound()
    }

    private fun readTypedCompound(): LinkedHashMap<String, NbtValue> {
        val map = LinkedHashMap<String, NbtValue>()
        while (true) {
            val type = data[pos++].toInt()
            if (type == 0) break
            val fieldName = readName()
            map[fieldName] = readTypedPayload(type)
        }
        return map
    }

    private fun readTypedPayload(type: Int): NbtValue = when (type) {
        1 -> NbtValue.ByteVal(data[pos++].toInt())
        2 -> {
            val v = (data[pos].toInt() and 0xFF) or ((data[pos + 1].toInt() and 0xFF) shl 8)
            pos += 2
            NbtValue.ShortVal(v)
        }
        3 -> NbtValue.IntVal(readPayload(3) as Int)
        4 -> NbtValue.LongVal(readPayload(4) as Long)
        5 -> {
            var bits = 0
            for (i in 0..3) bits = bits or ((data[pos + i].toInt() and 0xFF) shl (8 * i))
            pos += 4
            NbtValue.FloatVal(bits)
        }
        6 -> {
            var bits = 0L
            for (i in 0..7) bits = bits or ((data[pos + i].toLong() and 0xFF) shl (8 * i))
            pos += 8
            NbtValue.DoubleVal(bits)
        }
        7 -> {
            val len = readPayload(3) as Int
            val bytes = data.copyOfRange(pos, pos + len)
            pos += len
            NbtValue.ByteArrayVal(bytes)
        }
        8 -> NbtValue.Str(readName())
        9 -> {
            val elemType = data[pos++].toInt()
            val len = readPayload(3) as Int
            NbtValue.ListVal(elemType, List(len) { readTypedPayload(elemType) })
        }
        10 -> NbtValue.CompoundVal(readTypedCompound())
        11 -> {
            val len = readPayload(3) as Int
            NbtValue.IntArrayVal(IntArray(len) { readPayload(3) as Int })
        }
        12 -> {
            val len = readPayload(3) as Int
            NbtValue.LongArrayVal(LongArray(len) { readPayload(4) as Long })
        }
        else -> throw IllegalArgumentException("未知 NBT 类型 $type")
    }
}

/** 带类型 NBT 值（level.dat 解析后原样回写用，保类型与顺序）。 */
internal sealed class NbtValue {
    data class ByteVal(val value: Int) : NbtValue()
    data class ShortVal(val value: Int) : NbtValue()
    data class IntVal(val value: Int) : NbtValue()
    data class LongVal(val value: Long) : NbtValue()
    data class FloatVal(val bits: Int) : NbtValue()
    data class DoubleVal(val bits: Long) : NbtValue()
    data class ByteArrayVal(val value: ByteArray) : NbtValue()
    data class Str(val value: String) : NbtValue()
    data class ListVal(val elemType: Int, val items: List<NbtValue>) : NbtValue()
    data class CompoundVal(val fields: LinkedHashMap<String, NbtValue>) : NbtValue()
    data class IntArrayVal(val value: IntArray) : NbtValue()
    data class LongArrayVal(val value: LongArray) : NbtValue()
}

internal fun NbtReader.readRootTyped(): LinkedHashMap<String, NbtValue> =
    readTypedRootFields()

internal fun writeTypedCompound(name: String, fields: Map<String, NbtValue>): ByteArray {
    val out = ByteArrayOutputStream()
    out.write(10)
    writeTypedName(out, name)
    writeTypedFields(out, fields)
    out.write(0)
    return out.toByteArray()
}

private fun writeTypedName(out: ByteArrayOutputStream, name: String) {
    val bytes = name.toByteArray(Charsets.UTF_8)
    out.write(bytes.size and 0xFF)
    out.write((bytes.size shr 8) and 0xFF)
    out.write(bytes)
}

private fun writeTypedFields(out: ByteArrayOutputStream, fields: Map<String, NbtValue>) {
    for ((fieldName, value) in fields) {
        out.write(nbtTypeOf(value))
        writeTypedName(out, fieldName)
        writeTypedPayload(out, value)
    }
}

private fun nbtTypeOf(value: NbtValue): Int = when (value) {
    is NbtValue.ByteVal -> 1
    is NbtValue.ShortVal -> 2
    is NbtValue.IntVal -> 3
    is NbtValue.LongVal -> 4
    is NbtValue.FloatVal -> 5
    is NbtValue.DoubleVal -> 6
    is NbtValue.ByteArrayVal -> 7
    is NbtValue.Str -> 8
    is NbtValue.ListVal -> 9
    is NbtValue.CompoundVal -> 10
    is NbtValue.IntArrayVal -> 11
    is NbtValue.LongArrayVal -> 12
}

private fun writeTypedPayload(out: ByteArrayOutputStream, value: NbtValue) {
    fun intLE(v: Int) {
        for (i in 0..3) out.write((v shr (8 * i)) and 0xFF)
    }
    fun longLE(v: Long) {
        for (i in 0..7) out.write(((v shr (8 * i)) and 0xFF).toInt())
    }
    when (value) {
        is NbtValue.ByteVal -> out.write(value.value and 0xFF)
        is NbtValue.ShortVal -> {
            out.write(value.value and 0xFF)
            out.write((value.value shr 8) and 0xFF)
        }
        is NbtValue.IntVal -> intLE(value.value)
        is NbtValue.LongVal -> longLE(value.value)
        is NbtValue.FloatVal -> intLE(value.bits)
        is NbtValue.DoubleVal -> longLE(value.bits)
        is NbtValue.ByteArrayVal -> {
            intLE(value.value.size)
            out.write(value.value)
        }
        is NbtValue.Str -> writeTypedName(out, value.value)
        is NbtValue.ListVal -> {
            out.write(value.elemType)
            intLE(value.items.size)
            for (item in value.items) writeTypedPayload(out, item)
        }
        is NbtValue.CompoundVal -> {
            writeTypedFields(out, value.fields)
            out.write(0)
        }
        is NbtValue.IntArrayVal -> {
            intLE(value.value.size)
            for (v in value.value) intLE(v)
        }
        is NbtValue.LongArrayVal -> {
            intLE(value.value.size)
            for (v in value.value) longLE(v)
        }
    }
}
