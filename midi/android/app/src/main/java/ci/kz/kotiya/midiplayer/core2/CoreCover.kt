package ci.kz.kotiya.midiplayer.core2

import androidx.compose.foundation.Canvas
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.sin

/** 与 iOS CoverPalette 同口径：12 策展色盘，禁随机 HSV。 */
data class CorePalette(
    val name: String, val mesh: List<Int>,
    val glow: Int, val melt: Int, val accent: Int,
) {
    val glowColor get() = Color(glow or 0xFF000000.toInt())
    val meltColor get() = Color(melt or 0xFF000000.toInt())
    val accentColor get() = Color(accent or 0xFF000000.toInt())
}

enum class CoreCoverTemplate { RIBBON, RING, MOSAIC, CONTOUR }

data class CoreCoverSignature(
    val fingerprint: String, val bpm: Double, val noteDensity: Double,
    val avgPitch: Double, val trackCount: Int,
    val pitchClassHistogram: List<Double>,
    val energyTimeline: List<Double>,
    val melody: List<CoreNote>,
)

object CoreCoverEngine {
    val curated = listOf(
        CorePalette("绯红黑胶", listOf(0x2b060d, 0x5c0e1e, 0x8f1d33, 0x3d0a16, 0xa62639, 0xd94f5c, 0x12040a, 0x2b060d, 0x57182a), 0x8f1d33, 0x1a0409, 0xff7a85),
        CorePalette("琥珀熔岩", listOf(0x2a1200, 0x5c2a05, 0x94450a, 0x3d1c02, 0xc46a12, 0xe89b3c, 0x140900, 0x2a1200, 0x63300a), 0x94450a, 0x1c0d02, 0xffb35c),
        CorePalette("电光钴蓝", listOf(0x4122e, 0xa2a66, 0x1448b8, 0x71c47, 0x1b5fe0, 0x4d8dff, 0x2081a, 0x4122e, 0xd3380), 0x1448b8, 0x30b21, 0x7fb0ff),
        CorePalette("复古橘红", listOf(0x2e0d04, 0x66200a, 0xb03a12, 0x471707, 0xd95a24, 0xf08a4b, 0x180702, 0x2e0d04, 0x7a2a0e), 0xb03a12, 0x1f0903, 0xff9e66),
        CorePalette("深海松绿", listOf(0x31a14, 0x7382b, 0xd5c46, 0x5261d, 0x12805f, 0x2fa37e, 0x2100c, 0x31a14, 0xa4634), 0xd5c46, 0x2120e, 0x5cc9a3),
        CorePalette("午夜极光青", listOf(0x2181f, 0x53845, 0xa5e73, 0x32630, 0xe8296, 0x2fb3c4, 0x10e13, 0x2181f, 0x74554), 0xa5e73, 0x21014, 0x5fd4e6),
        CorePalette("烟熏暮紫", listOf(0x170b26, 0x2e1750, 0x4a2780, 0x21103a, 0x6236a3, 0x8a5cc4, 0xd0618, 0x170b26, 0x381e66), 0x4a2780, 0x10081c, 0xb18fe0),
        CorePalette("暗金墨灰", listOf(0x1a1608, 0x38300f, 0x5c4e18, 0x26200b, 0x7a6620, 0xa38a38, 0xf0d04, 0x1a1608, 0x473b12), 0x5c4e18, 0x141106, 0xd4b85c),
        CorePalette("深靛荧光青", listOf(0xa0a2e, 0x16165c, 0x2222a3, 0x101047, 0xe7a8a, 0x17c4d9, 0x50518, 0xa0a2e, 0x1a1a73), 0x2222a3, 0x7071f, 0x3fe0f2),
        CorePalette("暗夜抹茶绿", listOf(0x101f08, 0x22400f, 0x38661a, 0x182e0b, 0x4e8a24, 0x76b33f, 0xa1405, 0x101f08, 0x2c5214), 0x38661a, 0xc1706, 0x9bd45c),
        CorePalette("酒红玫瑰金", listOf(0x26060f, 0x4d0e22, 0x7a1a38, 0x380a19, 0x9e2a4d, 0xc45c7a, 0x160309, 0x26060f, 0x5e1430), 0x7a1a38, 0x1a040b, 0xe08aa3),
        CorePalette("黑曜石银蓝", listOf(0xa1018, 0x182636, 0x2a425e, 0x111c29, 0x3d5e85, 0x6189b3, 0x5080d, 0xa1018, 0x20344a), 0x2a425e, 0x80d14, 0x93b8d9)
    )
    val fallback get() = curated[5]

    fun hashOf(fingerprint: String): Long {
        var h = 1469598103934665603L
        for (c in fingerprint) { h = h xor c.code.toLong(); h *= 1099511628211L }
        return h
    }

    fun selectPalette(bpm: Double, density: Double, tracks: Int, hash: Long): CorePalette {
        val range = when {
            bpm >= 140 || density >= 8 -> 0 until 4
            tracks >= 8 || density >= 4 -> 8 until 12
            else -> 4 until 8
        }
        return curated[range.first + ((hash ushr 8) % 4).toInt().coerceIn(0, 3)]
    }

    fun templateOf(hash: Long, neighbor: CoreCoverTemplate? = null): CoreCoverTemplate {
        var t = CoreCoverTemplate.entries[((hash ushr 16) % 4).toInt().coerceIn(0, 3)]
        if (t == neighbor) t = CoreCoverTemplate.entries[(t.ordinal + 1) % 4]
        return t
    }

    fun signature(fingerprint: String, parsed: CoreParsed): CoreCoverSignature {
        val dur = parsed.duration.coerceAtLeast(0.001)
        val hist = DoubleArray(12)
        parsed.notes.forEach { hist[it.pitch % 12] += it.velocity.toDouble() }
        val sum = hist.sum().coerceAtLeast(1.0)
        val energy = DoubleArray(40)
        parsed.notes.forEach {
            val i = ((it.start / dur) * 40).toInt().coerceIn(0, 39)
            energy[i] += it.velocity.toDouble()
        }
        val emax = energy.max().coerceAtLeast(1.0)
        val bpm = parsed.tempoSegments.firstOrNull()?.bpm ?: 120.0
        return CoreCoverSignature(
            fingerprint, bpm, parsed.notes.size / dur,
            if (parsed.notes.isEmpty()) 60.0 else parsed.notes.map { it.pitch }.average(),
            parsed.channels.size, hist.map { it / sum },
            energy.map { it / emax },
            parsed.notes.sortedByDescending { it.velocity }.take(100).sortedBy { it.start },
        )
    }
}

/** 程序化艺术封面：Mesh 径向晕染打底 + 4 模板，底部 28% 安全区。 */
@Composable
fun CoreCoverArt(
    signature: CoreCoverSignature,
    modifier: Modifier = Modifier,
    neighborTemplate: CoreCoverTemplate? = null,
    templateOverride: CoreCoverTemplate? = null,
) {
    val hash = remember(signature.fingerprint) { CoreCoverEngine.hashOf(signature.fingerprint) }
    val palette = remember(signature.fingerprint) {
        CoreCoverEngine.selectPalette(signature.bpm, signature.noteDensity, signature.trackCount, hash)
    }
    val template = templateOverride ?: CoreCoverEngine.templateOf(hash, neighborTemplate)
    Canvas(modifier) {
        val w = size.width; val h = size.height
        drawRect(Color(palette.mesh[6] or 0xFF000000.toInt()))
        // 3x3 mesh 近似：九团径向晕染
        for (i in 0 until 9) {
            val cx = w * (0.15f + 0.35f * (i % 3))
            val cy = h * (0.15f + 0.35f * (i / 3))
            drawCircle(
                Brush.radialGradient(
                    listOf(Color(palette.mesh[i] or 0xFF000000.toInt()).copy(alpha = 0.85f), Color.Transparent),
                    center = Offset(cx, cy), radius = w * 0.55f,
                ), radius = w * 0.55f, center = Offset(cx, cy),
            )
        }
        val safeH = h * 0.72f
        when (template) {
            CoreCoverTemplate.RIBBON -> {
                val dur = signature.melody.maxOfOrNull { it.end }?.coerceAtLeast(0.001) ?: 1.0
                signature.melody.forEach { n ->
                    val x = (n.start / dur).toFloat() * w * 0.9f + w * 0.05f
                    val y = safeH * (1f - (n.pitch - 21) / 88f).coerceIn(0f, 1f)
                    val len = ((n.end - n.start) / dur).toFloat() * w
                    drawRoundRect(
                        Color.White.copy(alpha = 0.25f + n.velocity / 127f * 0.6f),
                        topLeft = Offset(x, y), size = Size(len.coerceAtLeast(w * 0.04f), h * 0.022f),
                        cornerRadius = CornerRadius(h * 0.011f),
                    )
                }
            }
            CoreCoverTemplate.RING -> {
                val c = Offset(w / 2, safeH / 2)
                for (ring in 0 until 4) {
                    drawCircle(Color.White.copy(alpha = 0.18f), radius = w * (0.14f + ring * 0.09f),
                        center = c, style = Stroke(width = 2f))
                }
                signature.pitchClassHistogram.forEachIndexed { i, v ->
                    val a = (i / 12.0) * 2 * PI - PI / 2
                    val r = w * 0.41f
                    drawCircle(palette.accentColor.copy(alpha = (0.25 + v * 3).toFloat().coerceIn(0f, 1f)),
                        radius = (4 + v * 60).toFloat().coerceIn(4f, w * 0.05f),
                        center = Offset(c.x + (cos(a) * r).toFloat(), c.y + (sin(a) * r).toFloat()))
                }
            }
            CoreCoverTemplate.MOSAIC -> {
                val cell = w * 0.11f; val gap = w * 0.035f
                val x0 = (w - cell * 6 - gap * 5) / 2; val y0 = (safeH - cell * 6 - gap * 5) / 2
                for (i in 0 until 36) {
                    val e = signature.energyTimeline.getOrElse(i) { 0.2 }.toFloat()
                    val s = cell * (0.55f + e * 0.45f)
                    val cx = x0 + (i % 6) * (cell + gap) + cell / 2
                    val cy = y0 + (i / 6) * (cell + gap) + cell / 2
                    drawCircle(palette.accentColor.copy(alpha = e * 0.25f), radius = s * 0.9f,
                        center = Offset(cx, cy))
                    drawRoundRect(Color.White.copy(alpha = 0.15f + e * 0.65f),
                        topLeft = Offset(cx - s / 2, cy - s / 2), size = Size(s, s),
                        cornerRadius = CornerRadius(s * 0.32f))
                }
            }
            CoreCoverTemplate.CONTOUR -> {
                for (layer in 0 until 3) {
                    val path = Path()
                    val base = safeH * (0.45f + layer * 0.18f)
                    path.moveTo(0f, h)
                    signature.energyTimeline.forEachIndexed { i, e ->
                        val x = w * i / 39f
                        val y = base - e.toFloat() * safeH * 0.28f
                        if (i == 0) path.lineTo(x, y) else path.lineTo(x, y)
                    }
                    path.lineTo(w, h); path.close()
                    drawPath(path, palette.accentColor.copy(alpha = 0.16f + layer * 0.12f))
                    drawPath(path, Color.White.copy(alpha = 0.35f), style = Stroke(width = 1.5f))
                }
            }
        }
        // 底部融色安全区
        drawRect(
            Brush.verticalGradient(listOf(Color.Transparent, palette.meltColor), startY = h * 0.55f, endY = h),
            topLeft = Offset(0f, h * 0.55f), size = Size(w, h * 0.45f),
        )
    }
}
