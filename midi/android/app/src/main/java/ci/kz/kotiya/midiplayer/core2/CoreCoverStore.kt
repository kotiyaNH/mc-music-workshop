package ci.kz.kotiya.midiplayer.core2

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.util.LruCache
import java.io.InputStream
import java.io.File
import java.io.FileOutputStream
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import org.json.JSONObject

/**
 * 自定义封面覆盖（单曲/歌单/专辑按现有模型范围）：
 * - 作用域键：track:<曲目id> / playlist:<歌单id> /
 *   album:<专辑名>（安卓现无专辑实体，专辑键为预留口径，
 *   有专辑分组时按名生效，不虚构实体）。
 * - 预制图：12 张方形素材随包放 assets/covers/
 *   cover-preset-*.jpg，与 iOS Assets.xcassets
 *   CoverPreset*.imageset 同一套同文件名（E 线产出）。
 * - 自定义图：选图后方形中心裁切、缩到最长边 1024，
 *   存 filesDir/covers/ 私有目录，重启不丢。
 * - 边界：封面覆盖仅本机，不随曲库同步、不进导出包；
 *   预制图随 App 版本更新，自定义图删 App 数据即清。
 *   恢复默认/删除歌单清除引用，无引用自定义文件即删。
 */
enum class CoreCoverKind { PRESET, CUSTOM }

data class CoreCoverOverride(
    val kind: CoreCoverKind,
    /** PRESET=cover-preset-*；CUSTOM=私有目录文件名。 */
    val ref: String,
)

object CoreCoverStore {
    val PRESET_IDS: List<String> = listOf(
        "cover-preset-arch", "cover-preset-bridge",
        "cover-preset-fog", "cover-preset-iris",
        "cover-preset-lotus", "cover-preset-moonrise",
        "cover-preset-mountains", "cover-preset-stars",
        "cover-preset-sunrise", "cover-preset-waves",
        "cover-preset-wheat", "cover-preset-willow",
    )
    private val PRESET_EXTS = listOf("jpg", "png", "webp", "jpeg")

    private const val PREFS = "cover_overrides_v1"
    private const val KEY = "overrides_json"

    private val _overrides =
        MutableStateFlow<Map<String, CoreCoverOverride>>(emptyMap())
    val overrides: StateFlow<Map<String, CoreCoverOverride>> =
        _overrides.asStateFlow()
    private var loaded = false

    /**
     * 覆盖图缓存（16MiB）：列表行回收重进不再重解码。
     * 解码降采样到长边约 512（行内只显几十 dp、播放页
     * 大图 512 亦够），旧全尺寸 1024² 约 4MiB/张且在
     * 组合线程同步解，滚动必掉帧。
     */
    private val bitmapCache =
        object : LruCache<String, Bitmap>(16 * 1024 * 1024) {
            override fun sizeOf(
                key: String,
                value: Bitmap,
            ): Int = value.byteCount
        }

    private fun cacheKey(
        context: Context,
        override: CoreCoverOverride,
    ): String? = when (override.kind) {
        CoreCoverKind.PRESET -> "preset:" + override.ref
        CoreCoverKind.CUSTOM -> {
            val file = File(customDir(context), override.ref)
            if (file.isFile) {
                "custom:" + override.ref + ":" +
                    file.lastModified() + ":" + file.length()
            } else {
                null
            }
        }
    }

    /** 只查缓存不解码（组合期同步取，命中零闪烁）。 */
    fun cachedBitmapFor(
        context: Context,
        override: CoreCoverOverride,
    ): Bitmap? = cacheKey(context, override)
        ?.let { bitmapCache.get(it) }

    private fun decodeSampled(
        open: () -> InputStream?,
    ): Bitmap? {
        val bounds = BitmapFactory.Options().apply {
            inJustDecodeBounds = true
        }
        open()?.use {
            BitmapFactory.decodeStream(it, null, bounds)
        } ?: return null
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) {
            return null
        }
        var sample = 1
        while (bounds.outWidth / (sample * 2) >= 512 &&
            bounds.outHeight / (sample * 2) >= 512
        ) {
            sample *= 2
        }
        return open()?.use {
            BitmapFactory.decodeStream(
                it, null,
                BitmapFactory.Options().apply {
                    inSampleSize = sample
                },
            )
        }
    }

    fun trackKey(trackId: String) = "track:$trackId"
    fun playlistKey(playlistId: String) = "playlist:$playlistId"
    fun albumKey(albumName: String) = "album:${albumName.trim()}"

    @Synchronized
    fun ensureLoaded(context: Context) {
        if (loaded) return
        loaded = true
        val raw = context.applicationContext
            .getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .getString(KEY, null) ?: return
        _overrides.value = try {
            val obj = JSONObject(raw)
            val map = LinkedHashMap<String, CoreCoverOverride>()
            for (key in obj.keys()) {
                val value = obj.optString(key)
                val kind = when {
                    value.startsWith("preset:") -> CoreCoverKind.PRESET
                    value.startsWith("custom:") -> CoreCoverKind.CUSTOM
                    else -> continue
                }
                val ref = value.substringAfter(':')
                if (ref.isBlank() || ref.contains('/') ||
                    ref.contains('\\')
                ) {
                    continue
                }
                if (kind == CoreCoverKind.PRESET &&
                    ref !in PRESET_IDS
                ) {
                    continue
                }
                map[key] = CoreCoverOverride(kind, ref)
            }
            map
        } catch (_: Exception) {
            emptyMap()
        }
    }

    private fun persist(context: Context) {
        val obj = JSONObject()
        for ((key, value) in _overrides.value) {
            obj.put(
                key,
                (if (value.kind == CoreCoverKind.PRESET) {
                    "preset:"
                } else {
                    "custom:"
                }) + value.ref,
            )
        }
        context.applicationContext
            .getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit().putString(KEY, obj.toString()).apply()
    }

    fun overrideFor(
        context: Context,
        scopeKey: String,
    ): CoreCoverOverride? {
        ensureLoaded(context)
        return _overrides.value[scopeKey]
    }

    fun setPreset(context: Context, scopeKey: String, presetId: String) {
        require(presetId in PRESET_IDS) { "预制封面不存在：$presetId" }
        ensureLoaded(context)
        val old = _overrides.value[scopeKey]
        _overrides.value = _overrides.value +
            (scopeKey to CoreCoverOverride(CoreCoverKind.PRESET, presetId))
        persist(context)
        deleteCustomIfUnreferenced(context, old)
    }

    /** 恢复默认（删除覆盖）；自定义文件无引用即删。 */
    fun clear(context: Context, scopeKey: String) {
        ensureLoaded(context)
        val old = _overrides.value[scopeKey] ?: return
        _overrides.value = _overrides.value - scopeKey
        persist(context)
        deleteCustomIfUnreferenced(context, old)
    }

    /** 曲目文件改名后封面引用随迁（id 变）。 */
    fun renameTrack(context: Context, oldId: String, newId: String) {
        ensureLoaded(context)
        val oldKey = trackKey(oldId)
        val value = _overrides.value[oldKey] ?: return
        if (oldId == newId) return
        _overrides.value = (_overrides.value - oldKey) +
            (trackKey(newId) to value)
        persist(context)
    }

    private fun deleteCustomIfUnreferenced(
        context: Context,
        old: CoreCoverOverride?,
    ) {
        if (old?.kind != CoreCoverKind.CUSTOM) return
        if (_overrides.value.values.any {
                it.kind == CoreCoverKind.CUSTOM && it.ref == old.ref
            }
        ) {
            return
        }
        File(customDir(context), old.ref).delete()
    }

    private fun customDir(context: Context): File =
        File(context.applicationContext.filesDir, "covers")
            .apply { mkdirs() }

    /**
     * 相册/文件选图落盘：解码（有界采样）→ 方形中心裁切
     * → 最长边 1024 → JPEG 私有目录。失败抛人话错误，
     * 不改现有覆盖。返回新覆盖。
     */
    fun setCustomFromUri(
        context: Context,
        scopeKey: String,
        uri: Uri,
    ): CoreCoverOverride {
        ensureLoaded(context)
        val app = context.applicationContext
        val bounds = BitmapFactory.Options().apply {
            inJustDecodeBounds = true
        }
        app.contentResolver.openInputStream(uri)?.use {
            BitmapFactory.decodeStream(it, null, bounds)
        } ?: throw IllegalArgumentException("读不到所选图片")
        require(bounds.outWidth > 0 && bounds.outHeight > 0) {
            "所选文件不是可识别的图片"
        }
        var sample = 1
        while (bounds.outWidth / (sample * 2) >= 1024 &&
            bounds.outHeight / (sample * 2) >= 1024
        ) {
            sample *= 2
        }
        val decoded = app.contentResolver.openInputStream(uri)?.use {
            BitmapFactory.decodeStream(
                it, null,
                BitmapFactory.Options().apply { inSampleSize = sample },
            )
        } ?: throw IllegalArgumentException("图片解码失败")
        val square = centerSquare(decoded)
        val scaled = if (square.width > 1024) {
            Bitmap.createScaledBitmap(square, 1024, 1024, true)
        } else {
            square
        }
        val name = "custom_${System.currentTimeMillis()}_" +
            "${scopeKey.hashCode().toUInt().toString(16)}.jpg"
        val file = File(customDir(context), name)
        try {
            FileOutputStream(file).use { out ->
                require(
                    scaled.compress(Bitmap.CompressFormat.JPEG, 90, out),
                ) { "封面保存失败" }
                out.channel.force(true)
            }
        } catch (e: Throwable) {
            file.delete()
            throw e
        }
        val old = _overrides.value[scopeKey]
        val next = CoreCoverOverride(CoreCoverKind.CUSTOM, name)
        _overrides.value = _overrides.value + (scopeKey to next)
        persist(context)
        deleteCustomIfUnreferenced(context, old)
        return next
    }

    /** 方形中心裁切（预览与落盘同口径）。 */
    fun centerSquare(src: Bitmap): Bitmap {
        val side = minOf(src.width, src.height)
        if (side <= 0) return src
        val x = (src.width - side) / 2
        val y = (src.height - side) / 2
        return if (x == 0 && y == 0 && side == src.width &&
            side == src.height
        ) {
            src
        } else {
            Bitmap.createBitmap(src, x, y, side, side)
        }
    }

    /** 预览用：从 Uri 解一张有界图（不落盘）。 */
    fun decodePreview(context: Context, uri: Uri): Bitmap? {
        val app = context.applicationContext
        val bounds = BitmapFactory.Options().apply {
            inJustDecodeBounds = true
        }
        app.contentResolver.openInputStream(uri)?.use {
            BitmapFactory.decodeStream(it, null, bounds)
        } ?: return null
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
        var sample = 1
        while (bounds.outWidth / (sample * 2) >= 512 &&
            bounds.outHeight / (sample * 2) >= 512
        ) {
            sample *= 2
        }
        val decoded = app.contentResolver.openInputStream(uri)?.use {
            BitmapFactory.decodeStream(
                it, null,
                BitmapFactory.Options().apply { inSampleSize = sample },
            )
        } ?: return null
        return centerSquare(decoded)
    }

    /**
     * 覆盖图 Bitmap：预制读 assets/covers/（素材未进包
     * 返回 null 回退程序化），自定义读私有目录。
     */
    fun bitmapFor(
        context: Context,
        override: CoreCoverOverride,
    ): Bitmap? {
        val key = cacheKey(context, override) ?: return null
        bitmapCache.get(key)?.let { return it }
        val decoded = try {
            when (override.kind) {
                CoreCoverKind.PRESET -> {
                    var found: Bitmap? = null
                    for (ext in PRESET_EXTS) {
                        found = try {
                            decodeSampled {
                                context.applicationContext.assets
                                    .open(
                                        "covers/" +
                                            override.ref + "." + ext,
                                    )
                            }
                        } catch (_: Exception) {
                            null
                        }
                        if (found != null) break
                    }
                    found
                }
                CoreCoverKind.CUSTOM -> {
                    val file =
                        File(customDir(context), override.ref)
                    decodeSampled {
                        if (file.isFile) {
                            file.inputStream()
                        } else {
                            null
                        }
                    }
                }
            }
        } catch (_: Exception) {
            null
        }
        if (decoded != null) bitmapCache.put(key, decoded)
        return decoded
    }

    /** 预制素材是否已进包（网格占位/报告用）。 */
    fun presetAssetPresent(context: Context, presetId: String): Boolean {
        for (ext in PRESET_EXTS) {
            try {
                context.applicationContext.assets
                    .open("covers/$presetId.$ext").use { return true }
            } catch (_: Exception) {
                // 继续试
            }
        }
        return false
    }
}
