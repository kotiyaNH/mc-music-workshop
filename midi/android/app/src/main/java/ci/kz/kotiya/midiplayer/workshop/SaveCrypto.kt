package ci.kz.kotiya.midiplayer.workshop

import java.io.InputStream
import java.io.OutputStream
import java.util.Locale

/** 存档 db 加密状态：解密（明文 LevelDB）/ 网易加密。 */
enum class SaveEncryption { DECRYPTED, ENCRYPTED }

/**
 * 网易存档 db 加解密，口径复用 save-decrypt：
 * 魔数头 0x801D3001 + 正文 8 字节密钥循环 XOR，默认密钥
 * ASCII "88329851"；自定义密钥用 CURRENT 已知明文
 * "MANIFEST" 反推。加密范围只限 db 直接子文件
 * CURRENT / MANIFEST-* / *.ldb / *.sst（.log、LOCK、
 * presets.json 与 db 外文件一律明文原样）；旧魔数
 * 0x901D3001（旧版 AES）明确报错，不假装能处理。
 */
object SaveCrypto {

    val MAGIC: ByteArray = byteArrayOf(0x80.toByte(), 0x1D, 0x30, 0x01)
    val OLD_MAGIC: ByteArray = byteArrayOf(0x90.toByte(), 0x1D, 0x30, 0x01)
    val DEFAULT_KEY: ByteArray = "88329851".toByteArray(Charsets.US_ASCII)

    const val OLD_ENCRYPTION_MESSAGE =
        "检测到旧版加密（魔数 0x901D3001，AES），这种存档目前无法解密/注入"

    /** db 直接子文件名是否在加解密范围内（嵌套路径不算）。 */
    fun isCryptoDbName(name: String): Boolean {
        if (name.contains('/') || name.contains('\\')) return false
        val lower = name.lowercase(Locale.US)
        return lower == "current" ||
            isManifestName(name) ||
            (lower.endsWith(".ldb") && lower.length > 4) ||
            (lower.endsWith(".sst") && lower.length > 4)
    }

    /** 条目名是否为 [dbPrefix] 下直接子文件且在加解密范围内。 */
    fun isCryptoEntry(entryName: String, dbPrefix: String): Boolean {
        if (!entryName.startsWith(dbPrefix)) return false
        return isCryptoDbName(entryName.removePrefix(dbPrefix))
    }

    /** MANIFEST-<数字> 才算 LevelDB 的 MANIFEST 名。 */
    fun isManifestName(name: String): Boolean {
        val lower = name.lowercase(Locale.US)
        if (!lower.startsWith("manifest-")) return false
        val digits = lower.removePrefix("manifest-")
        return digits.isNotEmpty() && digits.all { it in '0'..'9' }
    }

    fun hasMagic(head: ByteArray): Boolean =
        head.size >= MAGIC.size &&
            MAGIC.indices.all { head[it] == MAGIC[it] }

    fun hasOldMagic(head: ByteArray): Boolean =
        head.size >= OLD_MAGIC.size &&
            OLD_MAGIC.indices.all { head[it] == OLD_MAGIC[it] }

    /** 旧魔数统一报错；[where] 为条目名，方便定位。 */
    fun requireNotOldMagic(head: ByteArray, where: String) {
        require(!hasOldMagic(head)) { "$OLD_ENCRYPTION_MESSAGE（$where）" }
    }

    private fun xorInPlace(data: ByteArray, key: ByteArray, offset: Int = 0) {
        require(key.size == 8) { "存档密钥必须是 8 字节" }
        for (i in data.indices) {
            data[i] = (data[i].toInt() xor
                key[(offset + i) % key.size].toInt()).toByte()
        }
    }

    /** 明文 -> 加密字节（魔数头 + XOR 正文）；空明文也加头，往返闭合。 */
    fun encrypt(plain: ByteArray, key: ByteArray = DEFAULT_KEY): ByteArray {
        val body = plain.copyOf()
        xorInPlace(body, key)
        return MAGIC + body
    }

    /** 加密字节 -> 明文；无魔数/旧魔数明确报错，不盲 XOR。 */
    fun decrypt(cipher: ByteArray, key: ByteArray): ByteArray {
        requireNotOldMagic(cipher, "db 文件")
        require(hasMagic(cipher)) { "db 文件缺少加密魔数头，无法解密" }
        val body = cipher.copyOfRange(MAGIC.size, cipher.size)
        xorInPlace(body, key)
        return body
    }

    /**
     * 按目标状态变换一份 db 字节：已是目标状态的识别靠魔数——
     * 目标加密且已有魔数则原样（保留原密钥），目标解密且
     * 无魔数则原样（明文混杂时不误伤）。
     */
    fun transform(
        data: ByteArray,
        target: SaveEncryption,
        key: ByteArray = DEFAULT_KEY,
    ): ByteArray = when (target) {
        SaveEncryption.ENCRYPTED ->
            if (hasMagic(data)) {
                data
            } else {
                requireNotOldMagic(data, "db 文件")
                encrypt(data, key)
            }
        SaveEncryption.DECRYPTED ->
            if (hasMagic(data)) decrypt(data, key) else {
                requireNotOldMagic(data, "db 文件")
                data
            }
    }

    /**
     * CURRENT 全文校验：恰好 MANIFEST-<数字> 加可选单个换行
     * （\n 或 \r\n），全串锚定；合法返回所指 MANIFEST 名。
     */
    fun validatedManifestName(plainCurrent: ByteArray): String? {
        val text = try {
            String(plainCurrent, Charsets.UTF_8)
        } catch (e: Exception) {
            return null
        }
        // 非法 UTF-8 会被替换字符吞掉，必须先确认往返一致
        if (!text.toByteArray(Charsets.UTF_8).contentEquals(plainCurrent)) {
            return null
        }
        val body = when {
            text.endsWith("\r\n") -> text.dropLast(2)
            text.endsWith("\n") -> text.dropLast(1)
            else -> text
        }
        return if (body.startsWith("MANIFEST-") && isManifestName(body)) {
            body
        } else {
            null
        }
    }

    /**
     * 从加密 CURRENT 识别密钥：先试默认密钥，解不出合法
     * CURRENT 再用已知明文 "MANIFEST" 反推自定义密钥，
     * 反推结果必须让 CURRENT 全文合法才可信（正文不足
     * 9 字节时反推校验恒真，拒绝假密钥）。
     * 返回 (密钥, CURRENT 所指 MANIFEST 名)。
     */
    fun detectKey(encryptedCurrent: ByteArray): Pair<ByteArray, String> {
        requireNotOldMagic(encryptedCurrent, "db/CURRENT")
        require(hasMagic(encryptedCurrent)) {
            "db/CURRENT 未加密，无法从中识别存档密钥"
        }
        val payload = encryptedCurrent.copyOfRange(
            MAGIC.size, encryptedCurrent.size,
        )
        val defaultPlain = payload.copyOf().also { xorInPlace(it, DEFAULT_KEY) }
        validatedManifestName(defaultPlain)?.let {
            return DEFAULT_KEY.copyOf() to it
        }
        require(payload.size >= 9) {
            "无法识别存档加密密钥（CURRENT 太短），可能不是网易版存档或格式已更新"
        }
        val known = "MANIFEST".toByteArray(Charsets.US_ASCII)
        val derived = ByteArray(8) {
            (payload[it].toInt() xor known[it].toInt()).toByte()
        }
        val plain = payload.copyOf().also { xorInPlace(it, derived) }
        val manifestName = validatedManifestName(plain)
            ?: throw IllegalArgumentException(
                "无法识别存档加密密钥（CURRENT 解不出 MANIFEST），" +
                    "可能不是网易版存档或格式已更新",
            )
        return derived to manifestName
    }

    /**
     * 流式变换大 db 条目（注入复制路径，不整份进内存）：
     * [encrypt] 为 true 时写魔数头并 XOR 明文流；为 false 时
     * 校验并剥魔数头、XOR 还原。调用方已确认输入状态与
     * [encrypt] 方向一致（明文->加密 / 加密->明文）。
     * [onBytes] 回报已读字节数（进度/总量上限），
     * [checkCancelled] 每块调用。
     */
    fun transformStream(
        input: InputStream,
        output: OutputStream,
        encrypt: Boolean,
        key: ByteArray,
        buffer: ByteArray,
        checkCancelled: () -> Unit = {},
        onBytes: (Long) -> Unit = {},
    ) {
        require(key.size == 8) { "存档密钥必须是 8 字节" }
        var offset = 0L
        if (encrypt) {
            output.write(MAGIC)
        } else {
            val head = ByteArray(MAGIC.size)
            var got = 0
            while (got < head.size) {
                checkCancelled()
                val n = input.read(head, got, head.size - got)
                if (n < 0) break
                got += n
            }
            onBytes(got.toLong())
            requireNotOldMagic(head.copyOf(got), "db 文件")
            require(got == head.size && hasMagic(head)) {
                "db 文件缺少加密魔数头，无法解密"
            }
        }
        while (true) {
            checkCancelled()
            val n = input.read(buffer)
            if (n < 0) break
            onBytes(n.toLong())
            val chunk = if (n == buffer.size) buffer else buffer.copyOf(n)
            xorInPlace(chunk, key, (offset % key.size).toInt())
            output.write(chunk, 0, n)
            offset += n
        }
    }
}
