package ci.kz.kotiya.midiplayer.ui2.shell

import android.os.Build
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.graphics.TileMode
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.graphics.layer.GraphicsLayer
import androidx.compose.ui.graphics.layer.drawLayer
import androidx.compose.ui.graphics.rememberGraphicsLayer
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.graphics.BlurEffect
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.unit.IntSize
import kotlin.math.roundToInt
import ci.kz.kotiya.midiplayer.DesktopStore
import ci.kz.kotiya.midiplayer.Ui2AccentStore
import ci.kz.kotiya.midiplayer.Win
import ci.kz.kotiya.midiplayer.ui2.Ui2WallpaperStore
import ci.kz.kotiya.midiplayer.ui2.ui2WallpaperCropRect

/**
 * 环境光底布：OLED 黑底 + 当前封面主色低明度大半径柔光，
 * 切歌/切卡 0.45s 平滑过渡（与 iOS 同口径）。同时把底布录进
 * GraphicsLayer，供每窗口裁剪模糊采样（真 backdrop，非半透明糊弄）。
 */
class AmbientLayer {
    var layer: GraphicsLayer? = null
    var rootLeftPx: Float = 0f
    var rootTopPx: Float = 0f
    // 底布版本：glow/壁纸/明暗变化时递增，窗口模糊缓存
    // 以此失效；静止时每窗不再每 draw 全量重录模糊层
    @Volatile var version: Int = 0
}

@Composable
fun AmbientBackdrop(
    glowColor: Color,
    ambient: AmbientLayer,
    modifier: Modifier = Modifier,
    motionEnabled: Boolean = true,
) {
    // 动画总闸真控制极光过渡：优雅动画关或系统
    // 减动效 = 切歌主色直接切换
    val glow by animateColorAsState(
        // mono 画布中性：封面环境光去色保明度（封面
        // 本体保留彩色），非 mono 原样
        targetValue = Ui2AccentStore.monoGrayscale(glowColor),
        animationSpec = if (
            motionEnabled &&
            !ci.kz.kotiya.midiplayer.rememberReduceMotion()
        ) {
            tween(300)
        } else {
            snap()
        },
        label = "ambientGlow",
    )
    val layer = rememberGraphicsLayer()
    ambient.layer = layer
    // 自定义壁纸：读 store 状态参与重组，换图/调模糊压暗
    // 即时重录底布；壁纸录进同一层，窗口 backdrop 采样
    // 到的就是壁纸（见 Ui2Wallpaper.kt）。
    val context = LocalContext.current
    remember { Ui2WallpaperStore.ensureInit(context) }
    val wallpaperState = Ui2WallpaperStore.state
    val wallpaperBitmap = Ui2WallpaperStore.displayBitmap
    val wallpaperImage = remember(wallpaperBitmap) {
        wallpaperBitmap?.asImageBitmap()
    }
    // 底布内容变化递增版本（不在 draw 内写状态）
    LaunchedEffect(
        glow, wallpaperState, wallpaperBitmap, Win.isDark,
        Ui2AccentStore.accentID,
    ) {
        ambient.version += 1
    }
    // 底布录制缓存键：静止时 Canvas 重绘只 drawLayer，
    // 不全屏重录（glow 过渡/换壁纸/改尺寸才重录）
    val recordCache = remember { AmbientRecordCache() }
    Box(
        modifier
            .fillMaxSize()
            .background(ShellTokens.OledBase)
            .onGloballyPositioned {
                val p = it.positionInRoot()
                ambient.rootLeftPx = p.x
                ambient.rootTopPx = p.y
            },
    ) {
        Canvas(Modifier.fillMaxSize()) {
            val recordKey = listOf<Any?>(
                glow, wallpaperState.version,
                wallpaperState.hasImage, wallpaperState.dimPercent,
                wallpaperState.cropZoom, wallpaperState.cropFocusX,
                wallpaperState.cropFocusY,
                System.identityHashCode(wallpaperBitmap),
                Win.isDark, size.width, size.height,
                Ui2AccentStore.accentID,
            )
            if (recordCache.key != recordKey) {
                recordCache.key = recordKey
            // 录制底布：窗口模糊采样源。录制内容与屏幕所见一致。
            layer.record(size = IntSize(size.width.roundToInt(), size.height.roundToInt())) {
                drawRect(ShellTokens.OledBase)
                // 自定义壁纸铺满裁剪（crop）：展示位图已按
                // 壁纸模糊降采样，放大双线性即真模糊；压暗
                // 叠罩在环境光之下，柔光仍可见。
                if (wallpaperImage != null && wallpaperState.hasImage) {
                    val dstW = size.width.roundToInt().coerceAtLeast(1)
                    val dstH = size.height.roundToInt().coerceAtLeast(1)
                    // 裁切取景：缩放/焦点与设置预览同数学
                    val rect = ui2WallpaperCropRect(
                        wallpaperImage.width, wallpaperImage.height,
                        dstW, dstH,
                        wallpaperState.cropZoom,
                        wallpaperState.cropFocusX,
                        wallpaperState.cropFocusY,
                    )
                    drawImage(
                        image = wallpaperImage,
                        srcOffset = rect.srcOffset,
                        srcSize = rect.srcSize,
                        dstOffset = IntOffset.Zero,
                        dstSize = IntSize(dstW, dstH),
                        filterQuality = FilterQuality.High,
                    )
                    if (wallpaperState.dimPercent > 0f) {
                        drawRect(
                            Color.Black.copy(
                                alpha = wallpaperState.dimPercent /
                                    100f * 0.85f,
                            ),
                        )
                    }
                    // 壁纸亮度不可控：全屏保底遮罩，
                    // 防反亮度壁纸把直压背景的正文打到
                    // 不可读；旧 0.78/0.85 把壁纸压成
                    // 近纯色、模糊看不见，现降到对比度
                    // 可算下限（压暗=0 最坏情况实算）：
                    // 深色纯白壁纸+黑罩 0.58 → 底布值
                    // 0.42，白字 5.3:1、主字 F5F0E9
                    // 约 4.7:1；浅色纯黑壁纸+画布罩
                    // 0.62 → 底布值约 0.61，主字
                    // 2D2520 约 5.3:1。次级字不直压
                    // 底布（走玻璃/标签罩），底部渐变
                    // 与默认压暗 30% 再叠加只会更稳。
                    drawRect(
                        if (Win.isDark) {
                            Color.Black.copy(alpha = 0.58f)
                        } else {
                            // mono 浅罩走中性画布 F7F7F7，
                            // 彩色套装经 monoOr 派生色相
                            Ui2AccentStore.monoOr(
                                Color(0xFFFAF9F5),
                                Ui2AccentStore.canvas(
                                    dark = false,
                                ),
                            ).copy(alpha = 0.62f)
                        },
                    )
                }
                // 环境彩光只深色（深色高光保留）；
                // 浅色撤彩色径向渐变
                if (Win.isDark) drawCircle(
                    brush = Brush.radialGradient(
                        colors = listOf(
                            glow.copy(alpha = 0.32f),
                            Color.Transparent,
                        ),
                        center = Offset(size.width * 0.28f, size.height * 0.16f),
                        radius = size.maxDimension * 0.62f,
                    ),
                    radius = size.maxDimension * 0.62f,
                    center = Offset(size.width * 0.28f, size.height * 0.16f),
                )
                if (Win.isDark) drawCircle(
                    brush = Brush.radialGradient(
                        colors = listOf(
                            glow.copy(alpha = 0.18f),
                            Color.Transparent,
                        ),
                        center = Offset(size.width * 0.86f, size.height * 0.78f),
                        radius = size.maxDimension * 0.55f,
                    ),
                    radius = size.maxDimension * 0.55f,
                    center = Offset(size.width * 0.86f, size.height * 0.78f),
                )
                // 底部压暗 60%（深色）/ 压亮（浅色）：Dock/窗口文字对比度兜底。
                drawRect(
                    brush = Brush.verticalGradient(
                        colors = listOf(
                            Color.Transparent,
                            if (Win.isDark) {
                                Color.Black.copy(alpha = 0.60f)
                            } else {
                                Color.White.copy(alpha = 0.55f)
                            },
                        ),
                        startY = size.height * 0.55f,
                        endY = size.height,
                    ),
                )
            }
            }
            drawLayer(layer)
        }
    }
}

private class AmbientRecordCache {
    var key: List<Any?>? = null
}

private class BlurRecordCache {
    var key: List<Any?>? = null
}

/**
 * 窗口玻璃背景模糊：仅有自定义壁纸时才采样环境光
 * 底布、裁剪到窗口圆角、BlurEffect 模糊；无壁纸
 * 直接 return 零模糊层，调用方 tint 实底（见
 * Ui2WallpaperStore.glassAlpha / ShellTokens），
 * 不为平滑渐变底布白挂一层 GPU 模糊。API <31 无
 * RenderEffect 时降级为半透明底，不假装有模糊。
 * 拖动中降采样录制，静止全采样；只录环境光层
 * （一屏一层玻璃，不叠下层窗口文字）。
 */
@Composable
fun Modifier.windowGlassBlur(
    ambient: AmbientLayer,
    cornerDp: Float,
    dragging: () -> Boolean,
): Modifier {
    val blurLayer = rememberGraphicsLayer()
    val density = LocalDensity.current.density
    // remember 无条件建：模糊开关跨 0% 时槽位结构不变化。
    var posPx by remember { mutableStateOf(Offset.Zero) }
    val clip = remember { Path() }
    val blurCache = remember { BlurRecordCache() }
    // 模糊强度真随设置滑杆（percent*1.2dp，25% = 定版 30dp）；
    // 0% 不模糊只留 tint，不假装有效果
    val blurPercent = DesktopStore.config.blurPercent
    if (!Ui2WallpaperStore.hasWallpaper ||
        Build.VERSION.SDK_INT < 31 || blurPercent <= 0f
    ) {
        return this
    }
    return this
        .onGloballyPositioned {
            val next = it.positionInRoot()
            if (next != posPx) posPx = next
        }
        .drawBehind {
            val source = ambient.layer ?: return@drawBehind
            val radiusPx = blurPercent * 1.2f * density
            val recordScale = if (dragging()) 0.25f else 0.5f
            val ox = posPx.x - ambient.rootLeftPx
            val oy = posPx.y - ambient.rootTopPx
            val cornerPx = cornerDp * density
            clip.reset()
            clip.addRoundRect(
                RoundRect(0f, 0f, size.width, size.height, CornerRadius(cornerPx, cornerPx)),
            )
            clipPath(clip) {
                // 缓存：位置（4px 量化）/尺寸/半径/采样/底布
                // 版本全同则复用已录模糊层，只 drawLayer。
                // 播放进度/滚动失效窗口时不再每 draw 全窗重录
                val cacheKey = listOf<Any?>(
                    (ox / 4f).roundToInt(), (oy / 4f).roundToInt(),
                    size.width, size.height, radiusPx,
                    recordScale, ambient.version,
                )
                if (blurCache.key != cacheKey) {
                    blurCache.key = cacheKey
                val scaledRadius = radiusPx * recordScale
                blurLayer.renderEffect = BlurEffect(scaledRadius, scaledRadius, TileMode.Clamp)
                blurLayer.record(
                    density = this,
                    layoutDirection = layoutDirection,
                    size = IntSize(
                        (size.width * recordScale).roundToInt().coerceAtLeast(1),
                        (size.height * recordScale).roundToInt().coerceAtLeast(1),
                    ),
                ) {
                    withTransform({
                        scale(recordScale, recordScale, Offset.Zero)
                        translate(-ox, -oy)
                    }) {
                        drawLayer(source)
                    }
                }
                }
                withTransform({ scale(1f / recordScale, 1f / recordScale, Offset.Zero) }) {
                    drawLayer(blurLayer)
                }
            }
        }
}
