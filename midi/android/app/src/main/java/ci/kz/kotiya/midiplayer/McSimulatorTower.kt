package ci.kz.kotiya.midiplayer

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameMillis
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ci.kz.kotiya.midiplayer.workshop.CommandSyntax
import ci.kz.kotiya.midiplayer.workshop.ExportOptions
import ci.kz.kotiya.midiplayer.workshop.MidiSong
import ci.kz.kotiya.midiplayer.workshop.MusicExporter
import ci.kz.kotiya.midiplayer.workshop.NoteEvent
import ci.kz.kotiya.midiplayer.workshop.Simulation
import ci.kz.kotiya.midiplayer.workshop.Sound
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
// 模块化拆分：自 McSimulator.kt 纯搬移，入口与逻辑不变。

// MARK: - 3D 预分配（G 性能）：常量表/面池/Path 全部复用，
// Canvas 每帧零集合分配（旧版每方块建 corners/faceIdx/shades
// 数组、每面建 Face+List<Offset>+Path、投影建 Pair）

/** 单位立方体 8 角（只读常量）。 */
internal val SIM_CORNERS = arrayOf(
    floatArrayOf(0f, 0f, 0f), floatArrayOf(1f, 0f, 0f),
    floatArrayOf(1f, 1f, 0f), floatArrayOf(0f, 1f, 0f),
    floatArrayOf(0f, 0f, 1f), floatArrayOf(1f, 0f, 1f),
    floatArrayOf(1f, 1f, 1f), floatArrayOf(0f, 1f, 1f),
)

/** 6 面顶点索引：顶/底/北/南/西/东（只读常量）。 */
internal val SIM_FACE_IDX = arrayOf(
    intArrayOf(3, 2, 6, 7),
    intArrayOf(0, 1, 5, 4),
    intArrayOf(0, 1, 2, 3),
    intArrayOf(4, 5, 6, 7),
    intArrayOf(0, 4, 7, 3),
    intArrayOf(1, 5, 6, 2),
)

// 方向光照：顶最亮、南/东次之、北/西暗、底最暗（同 iOS）
internal val SIM_SHADES = floatArrayOf(1.12f, 0.42f, 0.68f, 0.95f, 0.58f, 0.86f)
// MC 实体材质：命令块橙、连锁块青绿、当前亮黄白（同 iOS）
internal val SIM_CMD_COLOR = Color(0xFFD9822B)
internal val SIM_CHAIN_COLOR = Color(0xFF298C78)
internal val SIM_GLOW_COLOR = Color(0xFFFFF2BF)
internal val SIM_BUTTON_COLOR = Color(0xFFC65B5B)
internal val SIM_STROKE = Stroke(width = 2f)
internal val SIM_GRID_DARK = Color.White.copy(alpha = 0.10f)
internal val SIM_GRID_LIGHT = Color.Black.copy(alpha = 0.10f)
internal val SIM_DONE_DARK = Color(0xFF3A3A40)
internal val SIM_DONE_LIGHT = Color(0xFFC9C9CE)
internal val SIM_CHAIN_DARK = Color(0xFF7A7A82)
internal val SIM_CHAIN_LIGHT = Color(0xFF8E8E96)
internal val SIM_BLOCK_DARK = Color(0xFFD8D8DC)
internal val SIM_BLOCK_LIGHT = Color(0xFF5A5A60)
internal val SIM_BG_DARK = Color(0xFF101014)
internal val SIM_BG_LIGHT = Color(0xFFF2F2F4)

/** 可复用面片：字段原地改写，池化跨帧复用不新建。 */
internal class SimFace {
    var depth = 0f
    /** 4 顶点 x/y 交错。 */
    val pts = FloatArray(8)
    var color: Color = Color.Black
    var stroke = false
}

internal val SIM_FACE_COMPARATOR = Comparator<SimFace> { a, b ->
    b.depth.compareTo(a.depth)
}

/** 3D 漫游：透视投影 + 画家算法，方块数超上限抽稀绘制保帧率，
 *  当前触发块永远绘制。颜色黑白灰：命令块浅、连锁深、按钮红、
 *  已触发变暗、当前白亮。tick/active 在 draw 阶段读 State，
 *  逐帧只重绘 Canvas；faces/Path/投影缓冲全部预分配复用。 */
@Composable
internal fun SimTower3D(
    sim: Simulation,
    activeState: State<Int>,
    tickState: State<Float>,
    heightDp: Int = 240,
) {
    var yaw by remember { mutableFloatStateOf(0.7f) }
    var pitch by remember { mutableFloatStateOf(0.55f) }
    var zoom by remember { mutableFloatStateOf(1f) }
    val dark = Win.isDark
    // 预分配复用：面池（按需扩容后跨帧复用）、单条 Path、
    // 8 角投影缓冲（x/y/depth×8）、网格端点缓冲
    val facePool = remember { ArrayList<SimFace>(256) }
    val facePath = remember { Path() }
    val groundPath = remember { Path() }
    val skyBrush = remember(dark) {
        androidx.compose.ui.graphics.Brush.verticalGradient(
            if (dark) {
                listOf(Color(0xFF0A0F24), Color(0xFF294061))
            } else {
                listOf(Color(0xFF8CB8E6), Color(0xFFE0EDF7))
            },
        )
    }
    val proj = remember { FloatArray(24) }
    val gridPts = remember { FloatArray(6) }
    // chain 判定预计算：不在每帧对每块做字符串 contains
    val winVisible = LocalWinVisible.current
    val isChain = remember(sim) {
        BooleanArray(sim.blocks.size) {
            sim.blocks[it].blockName.contains("chain")
        }
    }
    Canvas(
        Modifier.fillMaxWidth().height(heightDp.dp)
            .clip(RoundedCornerShape(14.dp))
            .background(if (dark) SIM_BG_DARK else SIM_BG_LIGHT)
            .pointerInput(Unit) {
                detectTransformGestures { _, pan, gestureZoom, _ ->
                    yaw += pan.x * 0.008f
                    pitch = (pitch + pan.y * 0.008f).coerceIn(0.08f, 1.35f)
                    zoom = (zoom * gestureZoom).coerceIn(0.35f, 4f)
                }
            },
    ) {
        // draw 阶段读：tick 推进只失效绘制，不重组；
        // 窗口最小化/遮挡时不读，播放时钟照常走但不重绘
        val tickFloat = if (winVisible) tickState.value else 0f
        val activeIndex = if (winVisible) activeState.value else -1
        val cx = sim.sizeX / 2f
        val cz = sim.sizeZ / 2f
        val cy = sim.sizeY / 2f
        val extent = max(sim.sizeX, max(sim.sizeY, sim.sizeZ)).toFloat()
            .coerceAtLeast(4f)
        val scale = min(size.width, size.height) / extent * 0.92f * zoom
        val cosY = cos(yaw); val sinY = sin(yaw)
        val cosP = cos(pitch); val sinP = sin(pitch)
        val halfW = size.width / 2f
        val halfH = size.height / 2f

        // 投影结果写进预分配缓冲，不建 Pair/Offset 列表
        fun projectInto(
            out: FloatArray, o: Int,
            x: Float, y: Float, z: Float,
        ) {
            val dx = x - cx; val dy = y - cy; val dz = z - cz
            val rx = dx * cosY - dz * sinY
            val rz = dx * sinY + dz * cosY
            val ry = dy * cosP - rz * sinP
            val depth = dy * sinP + rz * cosP
            // 轻透视：越远越小；分母钳制防大塔深度过零翻转爆炸
            val persp = (1f / max(0.35f, 1f + depth * 0.012f))
                .coerceAtMost(2.2f)
            out[o] = halfW + rx * scale * persp
            out[o + 1] = halfH - ry * scale * persp
            out[o + 2] = depth
        }

        // 天空渐变（MC 实体感，同 iOS）：夜空 / 莫奈蓝天
        drawRect(brush = skyBrush)
        // 地面：占地外扩 3 格填充 + 网格
        val margin = 3f
        groundPath.reset()
        projectInto(gridPts, 0, -margin, 0f, -margin)
        groundPath.moveTo(gridPts[0], gridPts[1])
        projectInto(gridPts, 0, sim.sizeX + margin, 0f, -margin)
        groundPath.lineTo(gridPts[0], gridPts[1])
        projectInto(
            gridPts, 0, sim.sizeX + margin, 0f, sim.sizeZ + margin,
        )
        groundPath.lineTo(gridPts[0], gridPts[1])
        projectInto(gridPts, 0, -margin, 0f, sim.sizeZ + margin)
        groundPath.lineTo(gridPts[0], gridPts[1])
        groundPath.close()
        drawPath(
            groundPath,
            if (dark) Color(0xFF1A291C) else Color(0xFF739E61),
        )
        val gridColor = Color.White.copy(
            alpha = if (dark) 0.14f else 0.28f,
        )
        val gridStepX = max(1, sim.sizeX / 48)
        for (i in -3..(sim.sizeX + 3) step gridStepX) {
            projectInto(gridPts, 0, i.toFloat(), 0f, -margin)
            projectInto(
                gridPts, 3, i.toFloat(), 0f, sim.sizeZ + margin,
            )
            drawLine(
                gridColor,
                Offset(gridPts[0], gridPts[1]),
                Offset(gridPts[3], gridPts[4]),
                strokeWidth = 1f,
            )
        }
        val gridStepZ = max(1, sim.sizeZ / 48)
        for (i in -3..(sim.sizeZ + 3) step gridStepZ) {
            projectInto(gridPts, 0, -margin, 0f, i.toFloat())
            projectInto(
                gridPts, 3, sim.sizeX + margin, 0f, i.toFloat(),
            )
            drawLine(
                gridColor,
                Offset(gridPts[0], gridPts[1]),
                Offset(gridPts[3], gridPts[4]),
                strokeWidth = 1f,
            )
        }

        var faceCount = 0
        fun addCube(
            x: Int, y: Int, z: Int, base: Color, stroke: Boolean,
        ) {
            for (c in 0 until 8) {
                val corner = SIM_CORNERS[c]
                projectInto(
                    proj, c * 3,
                    x + corner[0], y + corner[1], z + corner[2],
                )
            }
            for (fi in 0 until 6) {
                val idx = SIM_FACE_IDX[fi]
                val p0 = idx[0] * 3
                val p1 = idx[1] * 3
                val p2 = idx[2] * 3
                val p3 = idx[3] * 3
                // 背面剔除：屏幕空间叉积符号（顶面恒画保可读）
                val cross = (proj[p1] - proj[p0]) *
                    (proj[p2 + 1] - proj[p0 + 1]) -
                    (proj[p1 + 1] - proj[p0 + 1]) *
                    (proj[p2] - proj[p0])
                if (fi != 0 && cross <= 0f) continue
                val face = if (faceCount < facePool.size) {
                    facePool[faceCount]
                } else {
                    SimFace().also { facePool.add(it) }
                }
                faceCount++
                face.depth = (proj[p0 + 2] + proj[p1 + 2] +
                    proj[p2 + 2] + proj[p3 + 2]) * 0.25f
                face.pts[0] = proj[p0]; face.pts[1] = proj[p0 + 1]
                face.pts[2] = proj[p1]; face.pts[3] = proj[p1 + 1]
                face.pts[4] = proj[p2]; face.pts[5] = proj[p2 + 1]
                face.pts[6] = proj[p3]; face.pts[7] = proj[p3 + 1]
                val sh = SIM_SHADES[fi]
                face.color = Color(
                    (base.red * sh).coerceAtMost(1f),
                    (base.green * sh).coerceAtMost(1f),
                    (base.blue * sh).coerceAtMost(1f),
                    base.alpha,
                )
                face.stroke = stroke
            }
        }
        // 浮点保留率+确定性哈希：整数 stride 在阈值处突变抽稀
        val keepP = if (sim.blocks.size <= 2200) {
            1f
        } else {
            2200f / sim.blocks.size
        }
        for ((bi, block) in sim.blocks.withIndex()) {
            if (keepP < 1f && block.index != activeIndex) {
                var h = bi * 374761393 + 7919 * 668265263
                h = (h xor (h ushr 13)) * 1274126177
                val hash01 = ((h ushr 8) and 0xFFFF) / 65535f
                if (hash01 >= keepP) continue
            }
            // 逐 tick 点亮：当前亮黄白、刚触发 12 tick 余辉
            // 渐衰、已触发去饱和变暗、未触发材质原色（同 iOS）
            val material = if (isChain[bi]) {
                SIM_CHAIN_COLOR
            } else {
                SIM_CMD_COLOR
            }
            val age = tickFloat - block.tick
            val base = when {
                block.index == activeIndex -> SIM_GLOW_COLOR
                activeIndex >= 0 && age >= 0f && age < 12f -> {
                    val glow = (1f - age / 12f) * 0.75f
                    Color(
                        material.red + (SIM_GLOW_COLOR.red -
                            material.red) * glow,
                        material.green + (SIM_GLOW_COLOR.green -
                            material.green) * glow,
                        material.blue + (SIM_GLOW_COLOR.blue -
                            material.blue) * glow,
                    )
                }
                block.tick <= tickFloat && activeIndex >= 0 -> {
                    val grey = (material.red + material.green +
                        material.blue) / 3f
                    Color(
                        (material.red * 0.45f + grey * 0.55f) * 0.62f,
                        (material.green * 0.45f + grey * 0.55f) * 0.62f,
                        (material.blue * 0.45f + grey * 0.55f) * 0.62f,
                    )
                }
                else -> material
            }
            addCube(
                block.x, block.y, block.z, base,
                block.index == activeIndex,
            )
        }
        // 按钮（红，克制）
        addCube(
            sim.buttonX, sim.buttonY, sim.buttonZ,
            SIM_BUTTON_COLOR, false,
        )
        // 画家算法：只排本帧用到的池内面片，原地排序不分配
        java.util.Collections.sort(
            facePool.subList(0, faceCount), SIM_FACE_COMPARATOR,
        )
        for (i in 0 until faceCount) {
            val face = facePool[i]
            facePath.reset()
            facePath.moveTo(face.pts[0], face.pts[1])
            facePath.lineTo(face.pts[2], face.pts[3])
            facePath.lineTo(face.pts[4], face.pts[5])
            facePath.lineTo(face.pts[6], face.pts[7])
            facePath.close()
            drawPath(facePath, face.color)
            // 实体描边 + 内嵌面板线（面太小跳过内嵌保帧率）
            drawPath(
                facePath, Color.Black.copy(alpha = 0.30f),
                style = Stroke(width = 1f),
            )
            val cxp = (face.pts[0] + face.pts[2] + face.pts[4] +
                face.pts[6]) / 4f
            val cyp = (face.pts[1] + face.pts[3] + face.pts[5] +
                face.pts[7]) / 4f
            val spread = max(
                kotlin.math.abs(face.pts[0] - cxp),
                kotlin.math.abs(face.pts[1] - cyp),
            )
            if (spread > 9f) {
                facePath.reset()
                for (k in 0 until 4) {
                    val ix = cxp + (face.pts[k * 2] - cxp) * 0.58f
                    val iy = cyp + (face.pts[k * 2 + 1] - cyp) * 0.58f
                    if (k == 0) facePath.moveTo(ix, iy)
                    else facePath.lineTo(ix, iy)
                }
                facePath.close()
                drawPath(
                    facePath, Color.Black.copy(alpha = 0.35f),
                    style = Stroke(width = 1f),
                )
            }
            if (face.stroke) {
                // 内嵌已改写 facePath，重建外框再描红
                facePath.reset()
                facePath.moveTo(face.pts[0], face.pts[1])
                facePath.lineTo(face.pts[2], face.pts[3])
                facePath.lineTo(face.pts[4], face.pts[5])
                facePath.lineTo(face.pts[6], face.pts[7])
                facePath.close()
                drawPath(facePath, SIM_BUTTON_COLOR, style = SIM_STROKE)
            }
        }
    }
}
