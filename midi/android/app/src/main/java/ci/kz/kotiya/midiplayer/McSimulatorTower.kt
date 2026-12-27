package ci.kz.kotiya.midiplayer

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.runtime.Composable
import androidx.compose.runtime.State
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.unit.dp
import ci.kz.kotiya.midiplayer.workshop.Simulation
import ui.feice.mochi.shape.MochiRoundedRectangle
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
    a.depth.compareTo(b.depth)
}

/** 坐标打包（表面判定用）：各轴 21 位，覆盖边长/塔高上限。 */
internal fun simPackCoord(x: Int, y: Int, z: Int): Long =
    ((x.toLong() and 0x1FFFFF) shl 42) or
        ((y.toLong() and 0x1FFFFF) shl 21) or
        (z.toLong() and 0x1FFFFF)

/** 6 面邻格偏移，与 SIM_FACE_IDX 顶/底/北/南/西/东同序。 */
internal val SIM_FACE_NEIGHBOR = arrayOf(
    intArrayOf(0, 1, 0), intArrayOf(0, -1, 0),
    intArrayOf(0, 0, -1), intArrayOf(0, 0, 1),
    intArrayOf(-1, 0, 0), intArrayOf(1, 0, 0),
)

/** 轨道预览表面块预算：超限才等距抽表面块（见 SimTower3D）。 */
internal const val SIM_MAX_SURFACE_CUBES = 4000

/** 轨道预览：透视投影 + 画家算法，只渲染表面块/表面面，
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
    // 只渲染表面（用户定版）：占用集含按钮；表面块 = 任一
    // 邻格为空（底面贴地不算露出）。内部块整块不画、表面
    // 块的隐藏面逐面剔除，计数/导出仍走 sim 全量不受影响。
    // 排序 LongArray + 二分（同 3D 空间索引）：HashSet<Long>
    // 逐块装箱，十万块预览建塔纯开销。
    val occupied = remember(sim) {
        val arr = LongArray(sim.blocks.size + 1)
        for ((i, b) in sim.blocks.withIndex()) {
            arr[i] = simPackCoord(b.x, b.y, b.z)
        }
        arr[sim.blocks.size] =
            simPackCoord(sim.buttonX, sim.buttonY, sim.buttonZ)
        arr.sort()
        arr
    }
    val surfaceIdx = remember(sim, occupied) {
        val out = ArrayList<Int>()
        for ((i, b) in sim.blocks.withIndex()) {
            val exposed = SIM_FACE_NEIGHBOR.any { d ->
                !(d[1] == -1 && b.y <= 0) &&
                    occupied.binarySearch(
                        simPackCoord(b.x + d[0], b.y + d[1], b.z + d[2]),
                    ) < 0
            }
            if (exposed) out.add(i)
        }
        out
    }
    // 体素聚合（抽稀不分层）：表面块超预算时按 3D 空间格
    // 合并成连续大块平铺塔面，旧版按链序等距抽点会让
    // 顶/底层全表面块占满预算、中间层只剩周长被抽空，
    // 塔呈上下两片漂浮。聚合后相邻格无缝、轮廓连续。
    val renderCells = remember(sim, surfaceIdx) {
        if (surfaceIdx.size <= SIM_MAX_SURFACE_CUBES) {
            null
        } else {
            val k = kotlin.math.ceil(
                kotlin.math.sqrt(
                    surfaceIdx.size.toDouble() /
                        SIM_MAX_SURFACE_CUBES,
                ),
            ).toInt().coerceAtLeast(2)
            val map = LinkedHashMap<Long, IntArray>()
            // value: originX/Y/Z, chainCount, total, minTick
            for (bi in surfaceIdx) {
                val b = sim.blocks[bi]
                val ox = Math.floorDiv(b.x, k) * k
                val oy = Math.floorDiv(b.y, k) * k
                val oz = Math.floorDiv(b.z, k) * k
                val key = simPackCoord(ox, oy, oz)
                val cell = map.getOrPut(key) {
                    intArrayOf(ox, oy, oz, 0, 0, Int.MAX_VALUE)
                }
                if (isChain[bi]) cell[3]++
                cell[4]++
                if (b.tick < cell[5]) cell[5] = b.tick
            }
            map.values.map { c ->
                intArrayOf(
                    c[0], c[1], c[2],
                    min(k, sim.sizeX - c[0]).coerceAtLeast(1),
                    min(k, sim.sizeY - c[1]).coerceAtLeast(1),
                    min(k, sim.sizeZ - c[2]).coerceAtLeast(1),
                    if (c[3] * 2 >= c[4]) 1 else 0,
                    c[5],
                )
            }
        }
    }
    Canvas(
        Modifier.fillMaxWidth().height(heightDp.dp)
            .clip(MochiRoundedRectangle(14.dp))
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
        val cosY = cos(yaw); val sinY = sin(yaw)
        val cosP = cos(pitch); val sinP = sin(pitch)
        // fit 缩放变量：先单位投影算包围盒再定 scale/偏移，
        // 旧 min(w,h)/extent 公式旋转后必然四边裁切
        var scale = 1f
        var offX = 0f
        var offY = 0f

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
            // 轻透视：depth 越大越近、放大；钳制防爆炸
            val persp = (1f / max(0.35f, 1f - depth * 0.15f / extent))
                .coerceIn(0.85f, 1.18f)
            out[o] = offX + rx * scale * persp
            out[o + 1] = offY - ry * scale * persp
            out[o + 2] = depth
        }

        var minPx = Float.MAX_VALUE; var maxPx = -Float.MAX_VALUE
        var minPy = Float.MAX_VALUE; var maxPy = -Float.MAX_VALUE
        for (bx in floatArrayOf(-3f, sim.sizeX + 3f)) {
            for (by in floatArrayOf(0f, sim.sizeY.toFloat())) {
                for (bz in floatArrayOf(-3f, sim.sizeZ + 3f)) {
                    projectInto(gridPts, 0, bx, by, bz)
                    minPx = min(minPx, gridPts[0])
                    maxPx = max(maxPx, gridPts[0])
                    minPy = min(minPy, gridPts[1])
                    maxPy = max(maxPy, gridPts[1])
                }
            }
        }
        val bboxW = max(1f, maxPx - minPx)
        val bboxH = max(1f, maxPy - minPy)
        // fit bounds：四边留白 >=5% 短边，整塔完整入框，
        // 不贴圆角边裁切
        val fitPad = max(
            24f, min(size.width, size.height) * 0.05f,
        )
        scale = min(
            (size.width - fitPad * 2) / bboxW,
            (size.height - fitPad * 2) / bboxH,
        ) * zoom
        offX = size.width / 2f - (minPx + maxPx) / 2f * scale
        offY = size.height / 2f - (minPy + maxPy) / 2f * scale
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
        var skipHiddenCull = false
        fun addCube(
            x: Int, y: Int, z: Int, base: Color, stroke: Boolean,
            sx: Int = 1, sy: Int = 1, sz: Int = 1,
        ) {
            for (c in 0 until 8) {
                val corner = SIM_CORNERS[c]
                projectInto(
                    proj, c * 3,
                    x + corner[0] * sx, y + corner[1] * sy,
                    z + corner[2] * sz,
                )
            }
            for (fi in 0 until 6) {
                // 隐藏面剔除：邻格有块（或底面贴地）不画此面；
                // 当前触发块描边面例外保可读（stroke=true）
                if (!stroke && !skipHiddenCull &&
                    sx == 1 && sy == 1 && sz == 1) {
                    val d = SIM_FACE_NEIGHBOR[fi]
                    if ((d[1] == -1 && y <= 0) ||
                        occupied.binarySearch(
                            simPackCoord(x + d[0], y + d[1], z + d[2]),
                        ) >= 0
                    ) {
                        continue
                    }
                }
                val idx = SIM_FACE_IDX[fi]
                val p0 = idx[0] * 3
                val p1 = idx[1] * 3
                val p2 = idx[2] * 3
                val p3 = idx[3] * 3
                // 背面剔除：法线·朝相机方向（旧叉积因面表绕序
                // 成对同向，剔的是轴对不是朝向面，正面墙整面丢）
                val n = SIM_FACE_NEIGHBOR[fi]
                val facing = n[0] * cosP * sinY + n[1] * sinP +
                    n[2] * cosP * cosY
                if (!stroke && facing <= 0f) continue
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
        // 只画表面块（内部块不渲染）；表面块超预算才等距抽
        // 表面块保帧率（旧版哈希抽全量块会在塔面随机挖洞）。
        // 当前触发块恒画；计数/尺寸文本仍是 sim 全量口径。
        val surfStep = if (surfaceIdx.size <= SIM_MAX_SURFACE_CUBES) {
            1
        } else {
            (surfaceIdx.size + SIM_MAX_SURFACE_CUBES - 1) /
                SIM_MAX_SURFACE_CUBES
        }
        // 抽稀时不做隐藏面剔除，否则被抽邻块处透空挖洞
        skipHiddenCull = surfStep > 1
        if (renderCells != null) {
            skipHiddenCull = true
            for (cell in renderCells) {
                val material = if (cell[6] == 1) {
                    SIM_CHAIN_COLOR
                } else {
                    SIM_CMD_COLOR
                }
                val age = tickFloat - cell[7]
                val base = when {
                    activeIndex >= 0 && age >= 0f &&
                        age < 12f -> {
                        val glow = (1f - age / 12f) * 0.75f
                        Color(
                            material.red + (SIM_GLOW_COLOR.red -
                                material.red) * glow,
                            material.green +
                                (SIM_GLOW_COLOR.green -
                                    material.green) * glow,
                            material.blue +
                                (SIM_GLOW_COLOR.blue -
                                    material.blue) * glow,
                        )
                    }
                    cell[7] <= tickFloat && activeIndex >= 0 -> {
                        val grey = (material.red +
                            material.green + material.blue) / 3f
                        Color(
                            (material.red * 0.45f +
                                grey * 0.55f) * 0.62f,
                            (material.green * 0.45f +
                                grey * 0.55f) * 0.62f,
                            (material.blue * 0.45f +
                                grey * 0.55f) * 0.62f,
                        )
                    }
                    else -> material
                }
                addCube(
                    cell[0], cell[1], cell[2], base, false,
                    cell[3], cell[4], cell[5],
                )
            }
            // 当前触发块恒画原尺寸描边，不被聚合吞掉
            sim.blocks.getOrNull(activeIndex)?.let { b ->
                if (b.index == activeIndex) {
                    addCube(
                        b.x, b.y, b.z, SIM_GLOW_COLOR, true,
                    )
                }
            }
        }
        for ((si, bi) in surfaceIdx.withIndex()) {
            if (renderCells != null) break
            val block = sim.blocks[bi]
            if (surfStep > 1 && si % surfStep != 0 &&
                block.index != activeIndex &&
                si != surfaceIdx.lastIndex
            ) {
                continue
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
        // 连续圆角边：与 clip 同半径描边收口
        drawRoundRect(
            color = Color.Black.copy(
                alpha = if (dark) 0.35f else 0.14f,
            ),
            topLeft = Offset(1f, 1f),
            size = Size(size.width - 2f, size.height - 2f),
            cornerRadius = CornerRadius(14.dp.toPx()),
            style = Stroke(width = 1.5f),
        )
    }
}
