package ci.kz.kotiya.midiplayer.ui2

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.ImageDecoder
import android.graphics.Matrix
import android.media.ExifInterface
import android.net.Uri
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.blur
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ci.kz.kotiya.midiplayer.Win
import ui.feice.mochi.basic.MochiSurface
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.util.concurrent.Executors
import kotlin.math.max
import kotlin.math.roundToInt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * 自定义桌面壁纸（双端口径，与 iOS UI2Wallpaper.swift 对齐）：
 * 相册选图 → 降采样到长边 ≤2048、按 EXIF 转正、JPEG 落
 * filesDir/ui2_wallpaper.jpg；模糊/压暗 0~100 滑杆存
 * SharedPreferences「ui2_wallpaper」。桌面底布
 * （shell/AmbientBackdrop）读 [Ui2WallpaperStore.displayBitmap]
 * 录进环境光层，窗口 backdrop 采样到的就是壁纸本身。
 *
 * 壁纸模糊实现：把原图降采样成小图再由 GPU 双线性放大铺满
 * （真模糊、API 26+ 全可用，不依赖 RenderEffect）；模糊值
 * 越大小图越小。窗口模糊是另一条（DesktopStore.blurPercent
 * 0~100，默认 25），勿混。
 */
internal data class Ui2WallpaperState(
    val hasImage: Boolean = false,
    /** 壁纸模糊 0~100，默认 10（轻糊保图标/文字对比） */
    val blurPercent: Float = Ui2WallpaperStore.DEFAULT_BLUR,
    /** 壁纸压暗 0~100，默认 30 */
    val dimPercent: Float = Ui2WallpaperStore.DEFAULT_DIM,
    /** 换图/恢复默认时自增，消费方据此重读位图 */
    val version: Long = 0L,
)

internal object Ui2WallpaperStore {
    const val DEFAULT_BLUR = 10f
    const val DEFAULT_DIM = 30f
    private const val PREFS = "ui2_wallpaper"
    private const val KEY_HAS = "has_image"
    private const val KEY_BLUR = "blur_percent"
    private const val KEY_DIM = "dim_percent"
    private const val FILE_NAME = "ui2_wallpaper.jpg"
    private const val MAX_DIM = 2048
    private const val MAX_IMPORT_BYTES = 160L * 1024L * 1024L

    var state by mutableStateOf(Ui2WallpaperState())
        private set

    /** 铺桌面用的位图：模糊>0 时为降采样小图（放大即糊）。 */
    var displayBitmap by mutableStateOf<Bitmap?>(null)
        private set

    private var appContext: Context? = null
    private var original: Bitmap? = null
    private val io = Executors.newSingleThreadExecutor()
    @Volatile private var pendingBlur: Float? = null

    fun ensureInit(context: Context) {
        if (appContext != null) return
        synchronized(this) {
            if (appContext != null) return
            val ctx = context.applicationContext
            appContext = ctx
            val prefs = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val file = File(ctx.filesDir, FILE_NAME)
            val has = prefs.getBoolean(KEY_HAS, false) && file.isFile
            state = Ui2WallpaperState(
                hasImage = has,
                blurPercent = prefs.getFloat(KEY_BLUR, DEFAULT_BLUR)
                    .takeIf { it.isFinite() }?.coerceIn(0f, 100f)
                    ?: DEFAULT_BLUR,
                dimPercent = prefs.getFloat(KEY_DIM, DEFAULT_DIM)
                    .takeIf { it.isFinite() }?.coerceIn(0f, 100f)
                    ?: DEFAULT_DIM,
                version = 1L,
            )
            if (has) {
                io.execute {
                    val bmp = runCatching {
                        BitmapFactory.decodeFile(file.absolutePath)
                    }.getOrNull()
                    if (bmp != null) {
                        original = bmp
                        refreshDisplay(state.blurPercent)
                    } else {
                        // 文件损坏：清标记回默认底，不留假壁纸
                        prefs.edit().putBoolean(KEY_HAS, false).apply()
                        state = state.copy(
                            hasImage = false,
                            version = state.version + 1,
                        )
                    }
                }
            }
        }
    }

    private fun prefs() = appContext?.getSharedPreferences(
        PREFS, Context.MODE_PRIVATE,
    )

    /** 拖动中 persist=false 只更新状态（桌面实时跟随），松手落盘。 */
    fun setBlurPercent(v: Float, persist: Boolean = true) {
        val clamped = v.takeIf { it.isFinite() }
            ?.coerceIn(0f, 100f) ?: DEFAULT_BLUR
        if (clamped == state.blurPercent && !persist) return
        state = state.copy(blurPercent = clamped)
        if (persist) prefs()?.edit()?.putFloat(KEY_BLUR, clamped)?.apply()
        pendingBlur = clamped
        io.execute {
            val target = pendingBlur ?: return@execute
            pendingBlur = null
            refreshDisplay(target)
        }
    }

    fun setDimPercent(v: Float, persist: Boolean = true) {
        val clamped = v.takeIf { it.isFinite() }
            ?.coerceIn(0f, 100f) ?: DEFAULT_DIM
        state = state.copy(dimPercent = clamped)
        if (persist) prefs()?.edit()?.putFloat(KEY_DIM, clamped)?.apply()
    }

    /** 恢复默认：删图 + 模糊/压暗回默认，桌面回环境光底布。 */
    fun reset() {
        val ctx = appContext ?: return
        io.execute {
            runCatching { File(ctx.filesDir, FILE_NAME).delete() }
        }
        original = null
        displayBitmap = null
        state = Ui2WallpaperState(version = state.version + 1)
        prefs()?.edit()
            ?.putBoolean(KEY_HAS, false)
            ?.putFloat(KEY_BLUR, DEFAULT_BLUR)
            ?.putFloat(KEY_DIM, DEFAULT_DIM)
            ?.apply()
    }

    /**
     * 导入相册图（阻塞 IO，调用方放 IO 线程）。返回 null 表示成功，
     * 否则返回可直接展示的失败原因；失败时旧壁纸原样保留。
     *
     * 先把 Photo Picker / 文件选择器的 URI 一次性复制到本机缓存，
     * 再从普通文件解码。旧实现对同一 URI 连续 openInputStream 三次，
     * 云相册、一次性授权或不可重开的 provider 会在第二次打开时失败，
     * 最终只剩一句「读不出来」。复制后优先 ImageDecoder（HEIF/AVIF/
     * WebP/动图首帧），再回退 BitmapFactory + EXIF。
     */
    fun importImage(context: Context, uri: Uri): String? {
        ensureInit(context)
        val ctx = appContext ?: return "壁纸存储尚未初始化，请重试"
        val source = File(ctx.cacheDir, "ui2_wallpaper_import.tmp")
        val mime = runCatching { ctx.contentResolver.getType(uri) }
            .getOrNull()
        try {
            runCatching {
                ctx.contentResolver.takePersistableUriPermission(
                    uri, android.content.Intent.FLAG_GRANT_READ_URI_PERMISSION,
                )
            }
            val copied = try {
                copyUriToFile(ctx, uri, source)
            } catch (_: SecurityException) {
                return "没有读到这张图的权限，请重新选择"
            } catch (_: IOException) {
                return "这张图还没下载到本机，请在相册里打开它后再选"
            }
            if (!copied) {
                return "这张图是空文件或超过 160 MB，换一张试试"
            }
            val decoded = try {
                decodeDownscaled(source)
            } catch (_: OutOfMemoryError) {
                return "这张图太大了，换一张分辨率低一点的试试"
            } ?: return if (mime.isNullOrBlank()) {
                "这个文件不是可识别的图片，换一张试试"
            } else {
                "暂不支持 $mime 格式，请换 JPG、PNG、WebP 或 HEIC 图片"
            }
            val bmp = flattenAlpha(decoded)
            val tmp = File(ctx.filesDir, "$FILE_NAME.tmp")
            val saved = runCatching {
                FileOutputStream(tmp).use { out ->
                    check(bmp.compress(Bitmap.CompressFormat.JPEG, 88, out))
                    out.flush()
                    out.fd.sync()
                }
                check(tmp.length() > 0L)
                val checkBounds = BitmapFactory.Options().apply {
                    inJustDecodeBounds = true
                }
                BitmapFactory.decodeFile(tmp.absolutePath, checkBounds)
                check(checkBounds.outWidth > 0 && checkBounds.outHeight > 0)
                val dst = File(ctx.filesDir, FILE_NAME)
                if (!tmp.renameTo(dst)) {
                    tmp.inputStream().use { input ->
                        FileOutputStream(dst).use { output ->
                            input.copyTo(output)
                            output.flush()
                            output.fd.sync()
                        }
                    }
                    tmp.delete()
                }
                dst.isFile && dst.length() > 0L
            }.getOrDefault(false)
            if (!saved) {
                runCatching { tmp.delete() }
                return "图片能读，但保存壁纸失败，请检查剩余空间后重试"
            }
            original = bmp
            prefs()?.edit()?.putBoolean(KEY_HAS, true)?.apply()
            state = state.copy(hasImage = true, version = state.version + 1)
            refreshDisplay(state.blurPercent)
            return null
        } finally {
            runCatching { source.delete() }
        }
    }

    private fun copyUriToFile(ctx: Context, uri: Uri, dst: File): Boolean {
        val input = ctx.contentResolver.openInputStream(uri)
            ?: throw IOException("openInputStream returned null")
        var total = 0L
        input.use { stream ->
            FileOutputStream(dst).use { out ->
                val buffer = ByteArray(64 * 1024)
                while (true) {
                    val read = stream.read(buffer)
                    if (read < 0) break
                    if (read == 0) continue
                    total += read
                    if (total > MAX_IMPORT_BYTES) return false
                    out.write(buffer, 0, read)
                }
                out.flush()
                out.fd.sync()
            }
        }
        return total > 0L
    }

    private fun decodeDownscaled(file: File): Bitmap? {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            runCatching {
                val source = ImageDecoder.createSource(file)
                return ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
                    decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                    val width = info.size.width
                    val height = info.size.height
                    val longest = max(width, height)
                    if (longest > MAX_DIM) {
                        val scale = MAX_DIM.toFloat() / longest
                        decoder.setTargetSize(
                            (width * scale).roundToInt().coerceAtLeast(1),
                            (height * scale).roundToInt().coerceAtLeast(1),
                        )
                    }
                }
            }
        }
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.absolutePath, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
        var sample = 1
        while (max(bounds.outWidth, bounds.outHeight) / (sample * 2) >= MAX_DIM) {
            sample *= 2
        }
        val opts = BitmapFactory.Options().apply {
            inSampleSize = sample
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        var bmp = BitmapFactory.decodeFile(file.absolutePath, opts)
            ?: return null
        val longest = max(bmp.width, bmp.height)
        if (longest > MAX_DIM) {
            val scale = MAX_DIM.toFloat() / longest
            bmp = Bitmap.createScaledBitmap(
                bmp,
                (bmp.width * scale).roundToInt().coerceAtLeast(1),
                (bmp.height * scale).roundToInt().coerceAtLeast(1),
                true,
            )
        }
        val orientation = runCatching {
            ExifInterface(file.absolutePath).getAttributeInt(
                ExifInterface.TAG_ORIENTATION,
                ExifInterface.ORIENTATION_NORMAL,
            )
        }.getOrDefault(ExifInterface.ORIENTATION_NORMAL)
        val matrix = Matrix()
        when (orientation) {
            ExifInterface.ORIENTATION_ROTATE_90 -> matrix.postRotate(90f)
            ExifInterface.ORIENTATION_ROTATE_180 -> matrix.postRotate(180f)
            ExifInterface.ORIENTATION_ROTATE_270 -> matrix.postRotate(270f)
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL ->
                matrix.postScale(-1f, 1f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL ->
                matrix.postScale(1f, -1f)
            ExifInterface.ORIENTATION_TRANSPOSE -> {
                matrix.postRotate(90f); matrix.postScale(-1f, 1f)
            }
            ExifInterface.ORIENTATION_TRANSVERSE -> {
                matrix.postRotate(270f); matrix.postScale(-1f, 1f)
            }
            else -> return bmp
        }
        return runCatching {
            Bitmap.createBitmap(bmp, 0, 0, bmp.width, bmp.height, matrix, true)
        }.getOrDefault(bmp)
    }

    /** JPEG 无透明通道：透明 PNG 先压到黑底，避免保存后发黑/花图。 */
    private fun flattenAlpha(src: Bitmap): Bitmap {
        if (!src.hasAlpha()) return src
        val flat = Bitmap.createBitmap(
            src.width, src.height, Bitmap.Config.ARGB_8888,
        )
        Canvas(flat).apply {
            drawColor(android.graphics.Color.BLACK)
            drawBitmap(src, 0f, 0f, null)
        }
        return flat
    }

    /** 按模糊值生成展示位图：0 = 原图；越大降采样越狠。 */
    private fun refreshDisplay(blurPercent: Float) {
        val src = original ?: run {
            displayBitmap = null
            return
        }
        if (blurPercent <= 0.5f) {
            displayBitmap = src
            return
        }
        // 100% → 长边约 24px 的色块；10% → 约 290px 轻糊
        val targetLong = (320f * Math.pow(
            0.5, (blurPercent / 100f * 3.7).toDouble(),
        )).roundToInt().coerceIn(16, 512)
        val longest = max(src.width, src.height)
        if (longest <= targetLong) {
            displayBitmap = src
            return
        }
        val scale = targetLong.toFloat() / longest
        displayBitmap = runCatching {
            Bitmap.createScaledBitmap(
                src,
                (src.width * scale).roundToInt().coerceAtLeast(1),
                (src.height * scale).roundToInt().coerceAtLeast(1),
                true,
            )
        }.getOrDefault(src)
    }
}

/**
 * 设置页「桌面壁纸」卡（外观分类挂载）：相册选图
 * （Photo Picker 优先，不可用回退 GetContent）、
 * 模糊/压暗 0~100 滑杆（拖动桌面实时生效、松手落盘）、
 * 恢复默认。预览带当前模糊/压暗效果。
 */
@Composable
internal fun Ui2WallpaperSettingsCard(modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    remember { Ui2WallpaperStore.ensureInit(context) }
    val state = Ui2WallpaperStore.state
    val bitmap = Ui2WallpaperStore.displayBitmap
    var status by remember { mutableStateOf<String?>(null) }
    var importing by remember { mutableStateOf(false) }

    fun onPicked(uri: Uri?) {
        if (uri == null) return
        importing = true
        status = null
        scope.launch {
            val error = withContext(Dispatchers.IO) {
                Ui2WallpaperStore.importImage(context, uri)
            }
            importing = false
            status = error ?: "壁纸已应用到桌面"
        }
    }

    val photoPicker = rememberLauncherForActivityResult(
        ActivityResultContracts.PickVisualMedia(),
    ) { onPicked(it) }
    val getContent = rememberLauncherForActivityResult(
        ActivityResultContracts.GetContent(),
    ) { onPicked(it) }

    Ui2Card(modifier) {
        Ui2SectionHeader(
            "04", "桌面壁纸",
            if (state.hasImage) "自定义" else "默认",
        )
        Spacer(Modifier.height(10.dp))
        // 预览框：MochiSurface 换芯（原自绘 clip+background）
        MochiSurface(
            modifier = Modifier.fillMaxWidth().height(110.dp),
            shape = RoundedCornerShape(14.dp),
            color = Win.ButtonBg,
            contentColor = Win.TextDim,
        ) {
        Box(
            Modifier.fillMaxSize(),
            contentAlignment = Alignment.Center,
        ) {
            if (bitmap != null) {
                Image(
                    bitmap = bitmap.asImageBitmap(),
                    contentDescription = "当前壁纸预览",
                    contentScale = ContentScale.Crop,
                    modifier = Modifier.fillMaxSize().let { mod ->
                        // 预览位图已含壁纸模糊；压暗叠罩与桌面同口径
                        if (Build.VERSION.SDK_INT >= 31 &&
                            state.blurPercent > 0.5f
                        ) {
                            mod.blur((state.blurPercent * 0.08f).dp)
                        } else {
                            mod
                        }
                    },
                )
                Box(
                    Modifier.fillMaxSize().background(
                        Color.Black.copy(
                            alpha = state.dimPercent / 100f * 0.85f,
                        ),
                    ),
                )
            } else {
                Text(
                    "未设置壁纸",
                    color = Win.TextDim, fontSize = 12.sp,
                )
            }
        }
        }
        Spacer(Modifier.height(10.dp))
        Row(
            Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Ui2PrimaryButton(
                if (importing) "导入中…" else "从相册选择",
                Modifier.weight(1f),
                enabled = !importing,
            ) {
                // 个别 OEM 报 Photo Picker 可用但启动抛
                // ActivityNotFound：兜底另一路，不崩
                val launched = runCatching {
                    if (ActivityResultContracts.PickVisualMedia
                            .isPhotoPickerAvailable(context)
                    ) {
                        photoPicker.launch(
                            PickVisualMediaRequest(
                                ActivityResultContracts.PickVisualMedia
                                    .ImageOnly,
                            ),
                        )
                    } else {
                        getContent.launch("image/*")
                    }
                }.isSuccess
                if (!launched) {
                    val fallback = runCatching {
                        getContent.launch("image/*")
                    }.isSuccess
                    if (!fallback) {
                        status = "打不开相册选择器，请换个文件管理器选图"
                    }
                }
            }
            Ui2GhostButton(
                "恢复默认",
                Modifier.weight(1f),
                enabled = state.hasImage ||
                    state.blurPercent != Ui2WallpaperStore.DEFAULT_BLUR ||
                    state.dimPercent != Ui2WallpaperStore.DEFAULT_DIM,
            ) {
                Ui2WallpaperStore.reset()
                status = "已恢复默认底布"
            }
        }
        var blurLocal by remember(state.blurPercent) {
            mutableFloatStateOf(state.blurPercent)
        }
        Ui2SliderRow(
            "壁纸模糊", "${blurLocal.roundToInt()}%",
            blurLocal, 0f..100f,
            enabled = state.hasImage,
            onValueChange = {
                blurLocal = it
                Ui2WallpaperStore.setBlurPercent(it, persist = false)
            },
            onValueChangeFinished = {
                Ui2WallpaperStore.setBlurPercent(blurLocal)
            },
        )
        var dimLocal by remember(state.dimPercent) {
            mutableFloatStateOf(state.dimPercent)
        }
        Ui2SliderRow(
            "壁纸压暗", "${dimLocal.roundToInt()}%",
            dimLocal, 0f..100f,
            enabled = state.hasImage,
            onValueChange = {
                dimLocal = it
                Ui2WallpaperStore.setDimPercent(it, persist = false)
            },
            onValueChangeFinished = {
                Ui2WallpaperStore.setDimPercent(dimLocal)
            },
        )
        status?.let {
            Text(
                it,
                color = Win.TextDim, fontSize = 12.sp,
                fontWeight = FontWeight.Medium,
                modifier = Modifier.padding(top = 2.dp),
            )
        }
    }
}
