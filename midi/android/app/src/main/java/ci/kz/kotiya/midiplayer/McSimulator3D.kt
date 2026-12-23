package ci.kz.kotiya.midiplayer

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.derivedStateOf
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
import androidx.compose.ui.input.pointer.changedToDown
import androidx.compose.ui.input.pointer.changedToUp
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ci.kz.kotiya.midiplayer.workshop.CommandSyntax
import ci.kz.kotiya.midiplayer.workshop.ExportOptions
import ci.kz.kotiya.midiplayer.workshop.MidiSong
import ci.kz.kotiya.midiplayer.workshop.MusicExporter
import ci.kz.kotiya.midiplayer.workshop.SimBlock
import ci.kz.kotiya.midiplayer.workshop.Simulation
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin

/**
 * 工坊 3D 强化（第一人称漫游，独立文件，只新建不改 McSimulator）：
 * 09 编号模块——站在塔外第一人称走动看命令方块塔：左下虚拟摇杆
 * 平移、拖动画布转视角、右下按住 前进/后退/升/降、点选命令方块
 * （或红按钮）在下方显示其真实命令文本（可选中复制），可飞到此块。
 * 坐标口径与 McSimulator/MusicExporter.buildSimulation 完全一致：
 * 方块 (x,y,z) 占 [x,x+1]×[y,y+1]×[z,z+1]，y 向上，index 即链序。
 *
 * 渲染：Canvas 自绘透视投影 + 近平面裁剪 + 背面剔除 + 画家算法
 * + 距离雾化，黑白灰玻璃（命令块浅、连锁深、按钮红、选中白+红描边）。
 * 性能克制：空间哈希只查视距内方块、候选超上限抽稀（选中块恒画）、
 * 面池/Path/投影缓冲预分配复用、移动帧循环仅在有输入且窗口可见时跑、
 * 相机状态在 draw 阶段读 State（逐帧只重绘 Canvas 不重组模块）。
 * 无碰撞（可穿墙飞），避免密塔内卡死；眼位钳在塔外扩 40 格内。
 *
 * 接入（二选一，勿与旧模块共用状态）：
 *  McSimulator3DModule(parsed, options, optionsKey, enterIndex)
 *    —— 与 McSimulatorModule 同签名同口径，内部后台自建 Simulation；
 *  McSimulator3DModule(simulation, enterIndex)
 *    —— 调用方已持有 Simulation 时直传，不重复构建。
 */

// MARK: - 常量（与 iOS McSimulator3DView 逐项一致）

/** 视距（格）：只画眼位半径内方块，远处靠雾化收尾。 */
private const val FP_VIEW_RADIUS = 30f

/** 点选射线最远距离（格）：略大于视距，雾里也能点。 */
private const val FP_PICK_RADIUS = 48f

/** 单帧候选方块上限：超限按步长抽稀，选中块恒画。 */
private const val FP_MAX_CUBES = 1800

/** 近平面（格）：面片裁剪到此深度外，贴脸/穿块不拉丝。 */
private const val FP_NEAR = 0.12f

/** 移动速度（格/秒），升降为其 0.8 倍。 */
private const val FP_SPEED = 7f

/** 拖动转视角灵敏度（弧度/像素）。 */
private const val FP_LOOK_SENS = 0.005f

/** 俯仰上限（弧度，约 83°），防翻转。 */
private const val FP_PITCH_MAX = 1.45f

/** 焦距 = 画布高 × 此值（垂直视场约 61°）。 */
private const val FP_FOCAL_K = 0.85f

private val FP_CORNERS = arrayOf(
    floatArrayOf(0f, 0f, 0f), floatArrayOf(1f, 0f, 0f),
    floatArrayOf(1f, 1f, 0f), floatArrayOf(0f, 1f, 0f),
    floatArrayOf(0f, 0f, 1f), floatArrayOf(1f, 0f, 1f),
    floatArrayOf(1f, 1f, 1f), floatArrayOf(0f, 1f, 1f),
)

/** 6 面顶点索引：顶/底/北/南/西/东（同 McSimulator）。 */
private val FP_FACE_IDX = arrayOf(
    intArrayOf(3, 2, 6, 7),
    intArrayOf(0, 1, 5, 4),
    intArrayOf(0, 1, 2, 3),
    intArrayOf(4, 5, 6, 7),
    intArrayOf(0, 4, 7, 3),
    intArrayOf(1, 5, 6, 2),
)

private val FP_SHADES = floatArrayOf(1.12f, 0.42f, 0.68f, 0.95f, 0.58f, 0.86f)
// MC 材质（同 iOS）：命令橙/连锁青绿/当前亮黄白
private val FP_CMD_COLOR = Color(0xFFD9822B)
private val FP_CHAIN_COLOR = Color(0xFF298C78)
private val FP_GLOW_COLOR = Color(0xFFFFF2BF)
private val FP_BUTTON_COLOR = Color(0xFFC65B5B)
private val FP_STROKE = Stroke(width = 2.5f)
private val FP_GRID_DARK = Color.White.copy(alpha = 0.10f)
private val FP_GRID_LIGHT = Color.Black.copy(alpha = 0.10f)
private val FP_CHAIN_DARK = Color(0xFF7A7A82)
private val FP_CHAIN_LIGHT = Color(0xFF8E8E96)
private val FP_BLOCK_DARK = Color(0xFFD8D8DC)
private val FP_BLOCK_LIGHT = Color(0xFF5A5A60)
private val FP_BG_DARK = Color(0xFF101014)
private val FP_BG_LIGHT = Color(0xFFF2F2F4)

/** 可复用面片：裁剪后最多 5 顶点，预留 6；字段原地改写跨帧复用。 */
private class FpFace {
    var depth = 0f
    var count = 0

    /** 屏幕坐标 x/y 交错，最多 6 点。 */
    val pts = FloatArray(12)
    var color: Color = Color.Black
    var stroke = false
}

private val FP_FACE_COMPARATOR = Comparator<FpFace> { a, b ->
    b.depth.compareTo(a.depth)
}

/**
 * 空间哈希（格长 16）：整塔再大，每帧/每次点选只碰眼位附近桶，
 * 不全表扫描（命令块上限 15 万）。chain 判定一并预计算，
 * 不在每帧对每块做字符串 contains。
 */
private class FpSpatialIndex(sim: Simulation) {
    val isChain = BooleanArray(sim.blocks.size) {
        sim.blocks[it].blockName.contains("chain")
    }
    private val buckets = HashMap<Long, IntArray>()

    init {
        val tmp = HashMap<Long, MutableList<Int>>()
        for ((i, b) in sim.blocks.withIndex()) {
            val key = key(cellOf(b.x), cellOf(b.y), cellOf(b.z))
            tmp.getOrPut(key) { ArrayList() }.add(i)
        }
        for ((k, v) in tmp) buckets[k] = v.toIntArray()
    }

    /** 把半径内桶的方块下标写入 out（先清空），返回 out。 */
    fun query(
        x: Float, y: Float, z: Float, radius: Float,
        out: ArrayList<Int>,
    ): ArrayList<Int> {
        out.clear()
        val x0 = cellOf(floor(x - radius).toInt())
        val x1 = cellOf(floor(x + radius).toInt())
        val y0 = cellOf(floor(y - radius).toInt())
        val y1 = cellOf(floor(y + radius).toInt())
        val z0 = cellOf(floor(z - radius).toInt())
        val z1 = cellOf(floor(z + radius).toInt())
        for (cx in x0..x1) for (cy in y0..y1) for (cz in z0..z1) {
            val arr = buckets[key(cx, cy, cz)] ?: continue
            for (i in arr) out.add(i)
        }
        return out
    }

    private fun cellOf(v: Int): Int = Math.floorDiv(v, CELL)

    private fun key(cx: Int, cy: Int, cz: Int): Long =
        ((cx + 2048).toLong() shl 42) or
            ((cy + 2048).toLong() shl 21) or
            (cz + 2048).toLong()

    private companion object {
        const val CELL = 16
    }
}

/**
 * 第一人称相机状态：眼位/朝向/摇杆/按住键/选中块全是 snapshot
 * State，Canvas 在 draw 阶段读、HUD 与信息区叶子读，移动逐帧
 * 不重组模块。朝向约定（与 iOS 一致）：yaw=0 朝 +Z，增大向右转
 * （朝 -X）；pitch>0 抬头。前向 f=(-sinYaw·cosPitch, sinPitch,
 * cosYaw·cosPitch)，右向 r=(-cosYaw,0,-sinYaw)，上向 u=r×f。
 * selectedIndex：-2 无选中，-1 红按钮，>=0 为 SimBlock.index。
 */
private class McFp3DState(sim: Simulation) {
    val eyeX = mutableFloatStateOf(0f)
    val eyeY = mutableFloatStateOf(0f)
    val eyeZ = mutableFloatStateOf(0f)
    val yaw = mutableFloatStateOf(0f)
    val pitch = mutableFloatStateOf(0f)
    val joyX = mutableFloatStateOf(0f)
    val joyY = mutableFloatStateOf(0f)
    val holdFwd = mutableStateOf(false)
    val holdBack = mutableStateOf(false)
    val holdUp = mutableStateOf(false)
    val holdDown = mutableStateOf(false)
    val selectedIndex = mutableIntStateOf(-2)
    // 逐 tick 点亮（同 08 模拟器口径，无声只点亮）
    val tickPlaying = mutableStateOf(false)
    val tickFloat = mutableFloatStateOf(0f)
    val activeIndex = mutableIntStateOf(-1)

    /** 任一移动输入激活（帧循环开关，变化才重组）。 */
    val anyInput: State<Boolean> = derivedStateOf {
        joyX.value != 0f || joyY.value != 0f ||
            holdFwd.value || holdBack.value ||
            holdUp.value || holdDown.value
    }

    init {
        reset(sim)
    }

    /** 出生点：塔正前方（-Z 侧）外，望向塔心。 */
    fun reset(sim: Simulation) {
        val dist = max(12f, max(sim.sizeX, sim.sizeZ) * 0.9f)
        eyeX.value = sim.sizeX / 2f
        eyeY.value = max(3f, sim.sizeY * 0.55f + 2f)
        eyeZ.value = -dist
        lookAt(
            sim.sizeX / 2f, sim.sizeY / 2f, sim.sizeZ / 2f,
        )
        selectedIndex.value = -2
        tickPlaying.value = false
        tickFloat.value = 0f
        activeIndex.value = -1
        clearInput()
    }

    fun clearInput() {
        joyX.value = 0f
        joyY.value = 0f
        holdFwd.value = false
        holdBack.value = false
        holdUp.value = false
        holdDown.value = false
    }

    private fun lookAt(tx: Float, ty: Float, tz: Float) {
        val dx = tx - eyeX.value
        val dy = ty - eyeY.value
        val dz = tz - eyeZ.value
        yaw.value = atan2(-dx, dz)
        pitch.value = atan2(dy, hypot(dx, dz))
            .coerceIn(-FP_PITCH_MAX, FP_PITCH_MAX)
    }

    /** 拖动转视角：右拖右转、上拖抬头。 */
    fun look(dxPx: Float, dyPx: Float) {
        yaw.value += dxPx * FP_LOOK_SENS
        pitch.value = (pitch.value - dyPx * FP_LOOK_SENS)
            .coerceIn(-FP_PITCH_MAX, FP_PITCH_MAX)
    }

    /** 摇杆输入：x 右移、y 前进，均 -1..1，带死区。 */
    fun setJoystick(x: Float, y: Float) {
        joyX.value = if (abs(x) < 0.08f) 0f else x.coerceIn(-1f, 1f)
        joyY.value = if (abs(y) < 0.08f) 0f else y.coerceIn(-1f, 1f)
    }

    /** 一帧移动：摇杆 + 按住键合成，水平面内走、升降独立。 */
    fun step(dtSec: Float, sim: Simulation) {
        if (dtSec <= 0f) return
        var strafe = joyX.value
        var forward = joyY.value +
            (if (holdFwd.value) 1f else 0f) -
            (if (holdBack.value) 1f else 0f)
        val mag = hypot(strafe, forward)
        if (mag > 1f) {
            strafe /= mag
            forward /= mag
        }
        val vertical = (if (holdUp.value) 1f else 0f) -
            (if (holdDown.value) 1f else 0f)
        val sy = sin(yaw.value)
        val cy = cos(yaw.value)
        // 右向 r=(-cy,0,-sy)，水平前向 fh=(-sy,0,cy)
        val vx = (-cy * strafe - sy * forward) * FP_SPEED
        val vz = (-sy * strafe + cy * forward) * FP_SPEED
        eyeX.value = (eyeX.value + vx * dtSec)
            .coerceIn(-40f, sim.sizeX + 40f)
        eyeZ.value = (eyeZ.value + vz * dtSec)
            .coerceIn(-40f, sim.sizeZ + 40f)
        eyeY.value = (eyeY.value + vertical * FP_SPEED * 0.8f * dtSec)
            .coerceIn(0.4f, sim.sizeY + 40f)
    }

    /** 飞到选中块前方 6 格并望向它（按钮同理）。 */
    fun flyToSelected(sim: Simulation) {
        val sel = selectedIndex.value
        val (bx, by, bz) = when {
            sel == -1 -> Triple(sim.buttonX, sim.buttonY, sim.buttonZ)
            sel >= 0 -> sim.blocks.getOrNull(sel)
                ?.let { Triple(it.x, it.y, it.z) } ?: return
            else -> return
        }
        val cx = bx + 0.5f
        val cy = by + 0.5f
        val cz = bz + 0.5f
        // 沿当前水平朝向退后，眼高对齐块心上方 1 格
        eyeX.value = (cx + sin(yaw.value) * 6f)
            .coerceIn(-40f, sim.sizeX + 40f)
        eyeZ.value = (cz - cos(yaw.value) * 6f)
            .coerceIn(-40f, sim.sizeZ + 40f)
        eyeY.value = (cy + 1f).coerceIn(0.4f, sim.sizeY + 40f)
        lookAt(cx, cy, cz)
    }

    /**
     * 点选：过触点的射线与视距内方块 AABB 求交，取最近者
     * （按钮一并参与）；射线落空时兜底取屏幕距离 30px 内
     * 最近的块心（远处小块好点），仍无则取消选中。
     */
    fun pick(
        sim: Simulation, index: FpSpatialIndex,
        tapX: Float, tapY: Float, width: Float, height: Float,
    ) {
        if (width <= 0f || height <= 0f) return
        val ex = eyeX.value
        val ey = eyeY.value
        val ez = eyeZ.value
        val sy = sin(yaw.value)
        val cy = cos(yaw.value)
        val sp = sin(pitch.value)
        val cp = cos(pitch.value)
        // f / r / u 基向量（见类注释）
        val fx = -sy * cp; val fy = sp; val fz = cy * cp
        val rx = -cy; val rz = -sy
        val ux = sy * sp; val uy = cp; val uz = -cy * sp
        val focal = height * FP_FOCAL_K
        val ax = (tapX - width / 2f) / focal
        val ay = (height / 2f - tapY) / focal
        val dx = fx + rx * ax + ux * ay
        val dy = fy + uy * ay
        val dz = fz + rz * ax + uz * ay

        val candidates = index.query(
            ex, ey, ez, FP_PICK_RADIUS, ArrayList(256),
        )
        var bestT = Float.POSITIVE_INFINITY
        var best = -2
        for (bi in candidates) {
            val b = sim.blocks[bi]
            val t = rayAabb(
                ex, ey, ez, dx, dy, dz,
                b.x.toFloat(), b.y.toFloat(), b.z.toFloat(),
            ) ?: continue
            if (t < bestT) {
                bestT = t
                best = b.index
            }
        }
        rayAabb(
            ex, ey, ez, dx, dy, dz,
            sim.buttonX.toFloat(), sim.buttonY.toFloat(),
            sim.buttonZ.toFloat(),
        )?.let { t ->
            if (t < bestT) {
                bestT = t
                best = -1
            }
        }
        if (best == -2) {
            // 兜底：块心投影离触点最近且在 30px 内
            var bestDist = 30f
            for (bi in candidates) {
                val b = sim.blocks[bi]
                val px = b.x + 0.5f - ex
                val py = b.y + 0.5f - ey
                val pz = b.z + 0.5f - ez
                val camZ = px * fx + py * fy + pz * fz
                if (camZ <= FP_NEAR) continue
                val sx = width / 2f +
                    (px * rx + pz * rz) / camZ * focal
                val syPx = height / 2f -
                    (px * ux + py * uy + pz * uz) / camZ * focal
                val d = hypot(sx - tapX, syPx - tapY)
                if (d < bestDist) {
                    bestDist = d
                    best = b.index
                }
            }
        }
        selectedIndex.value = best
    }

    /** 射线与单位方块 [bx,bx+1]×[by,by+1]×[bz,bz+1] 求交，
     *  返回沿射线参数 t（眼在块内为 0），不中返回 null。 */
    private fun rayAabb(
        ox: Float, oy: Float, oz: Float,
        dx: Float, dy: Float, dz: Float,
        bx: Float, by: Float, bz: Float,
    ): Float? {
        var tMin = 0f
        var tMax = Float.POSITIVE_INFINITY
        // X
        if (abs(dx) < 1e-6f) {
            if (ox < bx || ox > bx + 1f) return null
        } else {
            var t1 = (bx - ox) / dx
            var t2 = (bx + 1f - ox) / dx
            if (t1 > t2) { val tmp = t1; t1 = t2; t2 = tmp }
            tMin = max(tMin, t1); tMax = min(tMax, t2)
            if (tMin > tMax) return null
        }
        // Y
        if (abs(dy) < 1e-6f) {
            if (oy < by || oy > by + 1f) return null
        } else {
            var t1 = (by - oy) / dy
            var t2 = (by + 1f - oy) / dy
            if (t1 > t2) { val tmp = t1; t1 = t2; t2 = tmp }
            tMin = max(tMin, t1); tMax = min(tMax, t2)
            if (tMin > tMax) return null
        }
        // Z
        if (abs(dz) < 1e-6f) {
            if (oz < bz || oz > bz + 1f) return null
        } else {
            var t1 = (bz - oz) / dz
            var t2 = (bz + 1f - oz) / dz
            if (t1 > t2) { val tmp = t1; t1 = t2; t2 = tmp }
            tMin = max(tMin, t1); tMax = min(tMax, t2)
            if (tMin > tMax) return null
        }
        return tMin
    }
}

// MARK: - 模块入口（双签名，见文件头接入说明）

/** 与 McSimulatorModule 同签名：内部后台自建 Simulation，
 *  曲目/语法/布局变化即重建并复位视角，不串旧塔状态。 */
@Composable
internal fun McSimulator3DModule(
    parsed: MidiSong?,
    options: ExportOptions?,
    optionsKey: String,
    enterIndex: Int = 9,
) {
    var simulation by remember { mutableStateOf<Simulation?>(null) }
    var simError by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(parsed, optionsKey) {
        simulation = null
        simError = null
        val song = parsed ?: return@LaunchedEffect
        val opts = options ?: return@LaunchedEffect
        try {
            simulation = withContext(Dispatchers.Default) {
                MusicExporter.buildSimulation(song, opts)
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            simError = e.message ?: "模拟构建失败"
        }
    }
    McSimulator3DCard(
        sim = simulation,
        placeholder = when {
            parsed == null ->
                "选曲解析后，这里第一人称走进命令方块塔，" +
                    "点选任意方块看它的命令。"
            simError != null -> "3D 漫游不可用：$simError"
            else -> "模拟构建中…"
        },
        placeholderIsError = simError != null,
        enterIndex = enterIndex,
    )
}

/** 调用方已持有 Simulation 时直传（不重复构建）。 */
@Composable
internal fun McSimulator3DModule(
    simulation: Simulation?,
    enterIndex: Int = 9,
) {
    McSimulator3DCard(
        sim = simulation,
        placeholder = "选曲解析后，这里第一人称走进命令方块塔，" +
            "点选任意方块看它的命令。",
        placeholderIsError = false,
        enterIndex = enterIndex,
    )
}

@Composable
private fun McSimulator3DCard(
    sim: Simulation?,
    placeholder: String,
    placeholderIsError: Boolean,
    enterIndex: Int,
) {
    var showFull by remember { mutableStateOf(false) }
    ModuleCard("09", "工坊 3D 漫游", enterIndex = enterIndex) {
        if (sim == null) {
            Text(
                placeholder,
                color = if (placeholderIsError) {
                    Win.Danger
                } else {
                    Win.TextDim
                },
                fontSize = 12.sp,
            )
        } else {
            McSimulator3DContent(sim, onToggleFull = { showFull = true })
        }
    }
    if (showFull && sim != null) {
        androidx.compose.ui.window.Dialog(
            onDismissRequest = { showFull = false },
            properties = androidx.compose.ui.window.DialogProperties(
                usePlatformDefaultWidth = false,
            ),
        ) {
            Column(
                Modifier.fillMaxSize()
                    .background(Win.TitleBar)
                    .padding(14.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        "工坊 3D 漫游 · 全屏", color = Win.TextMain,
                        fontSize = 15.sp, fontWeight = FontWeight.Bold,
                        modifier = Modifier.weight(1f),
                    )
                    FpPill("退出全屏") { showFull = false }
                }
                McSimulator3DContent(sim, full = true)
            }
        }
    }
}

@Composable
private fun McSimulator3DContent(
    sim: Simulation,
    full: Boolean = false,
    onToggleFull: (() -> Unit)? = null,
) {
    // sim 换代即新状态/新索引：视角复位、选中清空，不串旧塔
    val state = remember(sim) { McFp3DState(sim) }
    val index = remember(sim) { FpSpatialIndex(sim) }
    val winVisible = LocalWinVisible.current
    val anyInput by state.anyInput

    // 移动帧循环：仅有输入且窗口可见时跑，静止零帧开销；
    // dt 钳 50ms，卡顿回来不瞬移
    val tickPlaying by state.tickPlaying
    LaunchedEffect(anyInput, tickPlaying, winVisible, state) {
        if ((!anyInput && !tickPlaying) || !winVisible) {
            return@LaunchedEffect
        }
        var lastMs = -1L
        while (true) {
            withFrameMillis { frameMs ->
                if (lastMs >= 0) {
                    val dt = ((frameMs - lastMs) / 1000f)
                        .coerceIn(0f, 0.05f)
                    if (anyInput) state.step(dt, sim)
                    // 逐 tick 点亮推进 20 tick/秒
                    if (state.tickPlaying.value) {
                        state.tickFloat.value = min(
                            sim.totalTicks.toFloat(),
                            state.tickFloat.value + dt * 20f,
                        )
                        var next = state.activeIndex.value + 1
                        while (next < sim.blocks.size &&
                            sim.blocks[next].tick <=
                            state.tickFloat.value
                        ) {
                            state.activeIndex.value =
                                sim.blocks[next].index
                            next++
                        }
                        if (state.tickFloat.value >=
                            sim.totalTicks.toFloat()
                        ) {
                            state.tickPlaying.value = false
                        }
                    }
                }
                lastMs = frameMs
            }
        }
    }
    DisposableEffect(state) {
        onDispose {
            state.clearInput()
            state.tickPlaying.value = false
        }
    }

    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Box(
            Modifier.size(6.dp).background(Win.TextDim, CircleShape),
        )
        Text(
            (if (sim.syntax == CommandSyntax.NETEASE) {
                "网易旧语法"
            } else {
                "国际新语法"
            }) + " · 占地 ${sim.sizeX}×${sim.sizeZ} · " +
                "高 ${sim.sizeY} 层 · ${sim.blocks.size} 块",
            color = Win.TextDim, fontSize = 11.sp,
            letterSpacing = 1.sp, maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f),
        )
        FpPill("复位视角") { state.reset(sim) }
        if (!full) {
            FpPill("全屏") { onToggleFull?.invoke() }
        }
    }
    Spacer(Modifier.height(8.dp))
    Box(
        Modifier.fillMaxWidth()
            .height(if (full) 640.dp else 280.dp)
            .clip(RoundedCornerShape(14.dp))
            .background(if (Win.isDark) FP_BG_DARK else FP_BG_LIGHT),
    ) {
        FpCanvas(
            sim = sim, state = state, index = index,
            winVisible = winVisible,
            modifier = Modifier.fillMaxSize(),
        )
        FpHud(
            state = state,
            modifier = Modifier.align(Alignment.TopStart)
                .padding(8.dp),
        )
        // 准星（纯装饰，不吃触摸：Box 无手势即透传给下层画布）
        Box(
            Modifier.align(Alignment.Center).size(14.dp, 1.5.dp)
                .background(Win.TextMain.copy(alpha = 0.75f)),
        )
        Box(
            Modifier.align(Alignment.Center).size(1.5.dp, 14.dp)
                .background(Win.TextMain.copy(alpha = 0.75f)),
        )
        FpJoystick(
            state = state,
            modifier = Modifier.align(Alignment.BottomStart)
                .padding(12.dp),
        )
        Column(
            modifier = Modifier.align(Alignment.BottomEnd)
                .padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
            horizontalAlignment = Alignment.End,
        ) {
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                FpHoldPill("升") { state.holdUp.value = it }
                FpHoldPill("降") { state.holdDown.value = it }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                FpHoldPill("前进") { state.holdFwd.value = it }
                FpHoldPill("后退") { state.holdBack.value = it }
            }
        }
    }
    Spacer(Modifier.height(4.dp))
    Text(
        "左摇杆走动 · 拖动转视角 · 按住前进/后退/升/降 · " +
            "点选方块看命令 · 红块=按钮",
        color = Win.TextDim, fontSize = 11.sp,
    )
    Spacer(Modifier.height(8.dp))
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        FpPill("按按钮点亮") {
            state.tickFloat.value = 0f
            state.activeIndex.value = -1
            state.tickPlaying.value = true
        }
        FpPill(if (tickPlaying) "暂停" else "播放") {
            if (!state.tickPlaying.value &&
                state.tickFloat.value >= sim.totalTicks.toFloat()
            ) {
                state.tickFloat.value = 0f
                state.activeIndex.value = -1
            }
            state.tickPlaying.value = !state.tickPlaying.value
        }
        Text(
            "tick ${state.tickFloat.value.toInt()} / ${sim.totalTicks}",
            color = Win.TextDim, fontSize = 11.sp,
            fontFamily = FontFamily.Monospace,
        )
    }
    Spacer(Modifier.height(8.dp))
    FpSelectedInfo(sim = sim, state = state)
}

/** 玻璃胶囊小按钮（点击型）。 */
@Composable
private fun FpPill(label: String, onClick: () -> Unit) {
    Box(
        Modifier.clip(RoundedCornerShape(50.dp))
            .background(Win.BarGlass)
            .border(1.dp, Win.GlassHighlight, RoundedCornerShape(50.dp))
            .clickable { onClick() }
            .padding(horizontal = 12.dp, vertical = 7.dp),
    ) {
        Text(
            label, color = Win.TextMain, fontSize = 12.sp,
            fontWeight = FontWeight.Bold, maxLines = 1,
        )
    }
}

/** 玻璃胶囊按住按钮：按下置 true、抬起/取消置 false，
 *  供前进/后退/升/降持续移动。 */
@Composable
private fun FpHoldPill(label: String, onHold: (Boolean) -> Unit) {
    Box(
        Modifier.clip(RoundedCornerShape(50.dp))
            .background(Win.BarGlass)
            .border(1.dp, Win.GlassHighlight, RoundedCornerShape(50.dp))
            .pointerInput(label) {
                awaitPointerEventScope {
                    while (true) {
                        val down = awaitPointerEvent().changes
                            .firstOrNull { it.changedToDown() }
                            ?: continue
                        down.consume()
                        onHold(true)
                        var done = false
                        while (!done) {
                            val event = awaitPointerEvent()
                            val change = event.changes
                                .firstOrNull { it.id == down.id }
                            if (change == null || !change.pressed) {
                                done = true
                            }
                            change?.consume()
                        }
                        onHold(false)
                    }
                }
            }
            .padding(horizontal = 14.dp, vertical = 9.dp),
    ) {
        Text(
            label, color = Win.TextMain, fontSize = 12.sp,
            fontWeight = FontWeight.Bold, maxLines = 1,
        )
    }
}

/** 虚拟摇杆：拖动方向即走动方向（上=前进），松手归零回中。
 *  摇杆头偏移在 layout 阶段读 State，拖动不重组。 */
@Composable
private fun FpJoystick(state: McFp3DState, modifier: Modifier) {
    Box(
        modifier.size(112.dp)
            .clip(CircleShape)
            .background(Win.GlassFill)
            .border(1.dp, Win.GlassHighlight, CircleShape)
            .pointerInput(state) {
                awaitPointerEventScope {
                    while (true) {
                        val down = awaitPointerEvent().changes
                            .firstOrNull { it.changedToDown() }
                            ?: continue
                        val center = Offset(
                            size.width / 2f, size.height / 2f,
                        )
                        val radius = size.width / 2f
                        fun update(pos: Offset) {
                            var dx = (pos.x - center.x) / radius
                            var dy = (pos.y - center.y) / radius
                            val mag = hypot(dx, dy)
                            if (mag > 1f) {
                                dx /= mag
                                dy /= mag
                            }
                            state.setJoystick(dx, -dy)
                        }
                        down.consume()
                        update(down.position)
                        var done = false
                        while (!done) {
                            val event = awaitPointerEvent()
                            val change = event.changes
                                .firstOrNull { it.id == down.id }
                            if (change == null || !change.pressed) {
                                done = true
                            } else if (change.pressed) {
                                update(change.position)
                            }
                            change?.consume()
                        }
                        state.setJoystick(0f, 0f)
                    }
                }
            },
        contentAlignment = Alignment.Center,
    ) {
        Box(
            Modifier.offset {
                IntOffset(
                    (state.joyX.value * 34.dp.toPx()).roundToInt(),
                    (-state.joyY.value * 34.dp.toPx()).roundToInt(),
                )
            }
                .size(44.dp)
                .clip(CircleShape)
                .background(Win.BarGlass)
                .border(1.dp, Win.GlassHighlight, CircleShape),
        )
    }
}

/** 坐标 HUD 叶子：眼位 + 朝向角，移动时只重组这一小块。 */
@Composable
private fun FpHud(state: McFp3DState, modifier: Modifier) {
    val deg = ((state.yaw.value * 180f / Math.PI.toFloat()) % 360f +
        360f) % 360f
    Box(
        modifier.clip(RoundedCornerShape(50.dp))
            .background(Win.BarGlass)
            .border(1.dp, Win.GlassHighlight, RoundedCornerShape(50.dp))
            .padding(horizontal = 10.dp, vertical = 5.dp),
    ) {
        Text(
            "X %.1f · Y %.1f · Z %.1f · %d°".format(
                state.eyeX.value, state.eyeY.value,
                state.eyeZ.value, deg.roundToInt(),
            ),
            color = Win.TextMain, fontSize = 11.sp,
            fontFamily = FontFamily.Monospace, maxLines = 1,
        )
    }
}

/** 选中信息叶子：命令方块显示链序/tick/坐标/方块名/命令文本
 *  （可选中复制），按钮显示触发说明；飞到此块/清除选中。 */
@Composable
private fun FpSelectedInfo(sim: Simulation, state: McFp3DState) {
    val sel = state.selectedIndex.value
    val block: SimBlock? = if (sel >= 0) {
        sim.blocks.getOrNull(sel)
    } else {
        null
    }
    Column(
        Modifier.fillMaxWidth()
            .clip(RoundedCornerShape(14.dp))
            .background(Win.ButtonBg)
            .border(1.dp, Win.GlassHighlight, RoundedCornerShape(14.dp))
            .padding(10.dp),
    ) {
        Text(
            when {
                block != null ->
                    "命令方块 #${block.index + 1} · " +
                        "tick ${block.tick} · " +
                        "(${block.x}, ${block.y}, ${block.z}) · " +
                        block.blockName
                sel == -1 ->
                    "按钮 · (${sim.buttonX}, ${sim.buttonY}, " +
                        "${sim.buttonZ})"
                else -> "未选中方块"
            },
            color = Win.TextDim, fontSize = 11.sp, letterSpacing = 1.sp,
            maxLines = 1, overflow = TextOverflow.Ellipsis,
        )
        Spacer(Modifier.height(4.dp))
        SelectionContainer {
            Text(
                when {
                    block != null -> block.command
                    sel == -1 -> "按此按钮触发整条命令链（回 08 " +
                        "模拟器按「按按钮」试听）。"
                    else -> "点选画面中任意命令方块，这里显示它的命令。"
                },
                color = Win.TextMain, fontSize = 12.sp,
                fontFamily = FontFamily.Monospace,
                maxLines = 6, overflow = TextOverflow.Ellipsis,
            )
        }
        if (sel != -2) {
            Spacer(Modifier.height(8.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                FpPill("飞到此块") { state.flyToSelected(sim) }
                FpPill("清除选中") { state.selectedIndex.value = -2 }
            }
        }
    }
}

// MARK: - 第一人称画布（投影/裁剪/拣选手势）

/**
 * 画布：拖动转视角、轻点拣选（同一手势内按位移/时长区分，
 * 不与摇杆/按钮抢触摸——它们是上层独立节点）。
 * 绘制：地面网格（近平面裁剪的线段）+ 视距内方块面片
 * （近平面裁剪多边形 + 背面剔除 + 雾化 + 画家排序）。
 * 缓冲全部 remember 预分配，逐帧零集合分配（拣选除外，低频）。
 */
@Composable
private fun FpCanvas(
    sim: Simulation,
    state: McFp3DState,
    index: FpSpatialIndex,
    winVisible: Boolean,
    modifier: Modifier,
) {
    val dark = Win.isDark
    val facePool = remember { ArrayList<FpFace>(512) }
    val facePath = remember { Path() }
    val proj = remember { FloatArray(24) } // 8 角相机空间 x/y/z
    val clipIn = remember { FloatArray(18) } // 面多边形入（6 点）
    val clipOut = remember { FloatArray(18) } // 裁剪出
    val segPts = remember { FloatArray(6) } // 网格线两端相机空间
    val candidates = remember { ArrayList<Int>(512) }

    Canvas(
        modifier.pointerInput(state, sim, index) {
            awaitPointerEventScope {
                while (true) {
                    val down = awaitPointerEvent().changes
                        .firstOrNull { it.changedToDown() }
                        ?: continue
                    down.consume()
                    val startPos = down.position
                    val startMs = down.uptimeMillis
                    var lastPos = down.position
                    var dragging = false
                    var done = false
                    while (!done) {
                        val event = awaitPointerEvent()
                        val change = event.changes
                            .firstOrNull { it.id == down.id }
                        if (change == null) {
                            done = true
                        } else if (change.changedToUp()) {
                            // 仅真抬起拣选，父级滚动抢走手势的
                            // cancel 不误选
                            if (change.changedToUp() && !dragging &&
                                change.uptimeMillis - startMs < 500 &&
                                (change.position - startPos)
                                    .getDistance() <
                                    viewConfiguration.touchSlop * 1.5f
                            ) {
                                state.pick(
                                    sim, index,
                                    change.position.x,
                                    change.position.y,
                                    size.width.toFloat(),
                                    size.height.toFloat(),
                                )
                            }
                            change.consume()
                            done = true
                        } else if (change.pressed) {
                            val delta = change.position - lastPos
                            if (!dragging &&
                                (change.position - startPos)
                                    .getDistance() >
                                    viewConfiguration.touchSlop
                            ) {
                                dragging = true
                            }
                            if (dragging) {
                                state.look(delta.x, delta.y)
                                change.consume()
                            }
                            lastPos = change.position
                        }
                    }
                }
            }
        },
    ) {
        // 窗口最小化/遮挡时不读相机状态、不绘制（底色仍在）
        if (!winVisible) return@Canvas
        val ex = state.eyeX.value
        val ey = state.eyeY.value
        val ez = state.eyeZ.value
        val selected = state.selectedIndex.value
        val sy = sin(state.yaw.value)
        val cy = cos(state.yaw.value)
        val sp = sin(state.pitch.value)
        val cp = cos(state.pitch.value)
        // 基向量：f 前 / r 右（y=0）/ u 上，见 McFp3DState 注释
        val fx = -sy * cp; val fy = sp; val fz = cy * cp
        val rx = -cy; val rz = -sy
        val ux = sy * sp; val uy = cp; val uz = -cy * sp
        val focal = size.height * FP_FOCAL_K
        val halfW = size.width / 2f
        val halfH = size.height / 2f
        // 雾化目标 = 天空地平线色（同 iOS）
        val bg = if (dark) Color(0xFF294061) else Color(0xFFE0EDF7)
        // 天空渐变
        drawRect(
            brush = androidx.compose.ui.graphics.Brush
                .verticalGradient(
                    listOf(
                        if (dark) Color(0xFF0A0F24)
                        else Color(0xFF8CB8E6),
                        bg,
                    ),
                ),
        )

        // 世界点 -> 相机空间 (x右, y上, z前) 写进预分配缓冲
        fun camInto(
            out: FloatArray, o: Int,
            x: Float, y: Float, z: Float,
        ) {
            val dx = x - ex; val dy = y - ey; val dz = z - ez
            out[o] = dx * rx + dz * rz
            out[o + 1] = dx * ux + dy * uy + dz * uz
            out[o + 2] = dx * fx + dy * fy + dz * fz
        }

        // 地面网格：占地范围内的线，近平面裁剪后投影；
        // 占地大时抽稀到约 48 条/向，保帧率
        val gridColor = if (dark) FP_GRID_DARK else FP_GRID_LIGHT
        // 网格线近平面裁剪+投影，屏幕两端写回 segPts[0..3]；
        // 整段在近平面后返回 false（绘制在调用处，不靠局部
        // 函数捕获 DrawScope 接收者）
        fun clipGrid(
            x0: Float, z0: Float, x1: Float, z1: Float,
        ): Boolean {
            camInto(segPts, 0, x0, 0f, z0)
            camInto(segPts, 3, x1, 0f, z1)
            var ax = segPts[0]; var ay = segPts[1]; var az = segPts[2]
            var bx = segPts[3]; var by = segPts[4]; var bz = segPts[5]
            if (az < FP_NEAR && bz < FP_NEAR) return false
            if (az < FP_NEAR || bz < FP_NEAR) {
                val t = (FP_NEAR - az) / (bz - az)
                val ix = ax + (bx - ax) * t
                val iy = ay + (by - ay) * t
                if (az < FP_NEAR) {
                    ax = ix; ay = iy; az = FP_NEAR
                } else {
                    bx = ix; by = iy; bz = FP_NEAR
                }
            }
            segPts[0] = halfW + ax / az * focal
            segPts[1] = halfH - ay / az * focal
            segPts[2] = halfW + bx / bz * focal
            segPts[3] = halfH - by / bz * focal
            return true
        }
        // 地面填充（占地外扩 6 格；四角任一在近平面后跳过）
        run {
            val gm = 6f
            val corners = arrayOf(
                floatArrayOf(-gm, -gm),
                floatArrayOf(sim.sizeX + gm, -gm),
                floatArrayOf(sim.sizeX + gm, sim.sizeZ + gm),
                floatArrayOf(-gm, sim.sizeZ + gm),
            )
            val pts = FloatArray(8)
            var ok = true
            for ((ci, c) in corners.withIndex()) {
                camInto(segPts, 0, c[0], 0f, c[1])
                if (segPts[2] < FP_NEAR) { ok = false; break }
                pts[ci * 2] = halfW + segPts[0] / segPts[2] * focal
                pts[ci * 2 + 1] =
                    halfH - segPts[1] / segPts[2] * focal
            }
            if (ok) {
                val gp = Path()
                gp.moveTo(pts[0], pts[1])
                gp.lineTo(pts[2], pts[3])
                gp.lineTo(pts[4], pts[5])
                gp.lineTo(pts[6], pts[7])
                gp.close()
                drawPath(
                    gp,
                    if (dark) Color(0xFF1A291C)
                    else Color(0xFF739E61),
                )
            }
        }
        val stepX = max(1, sim.sizeX / 48)
        var gx = -6
        while (gx <= sim.sizeX + 6) {
            if (clipGrid(
                    gx.toFloat(), -6f,
                    gx.toFloat(), sim.sizeZ + 6f,
                )
            ) {
                drawLine(
                    gridColor,
                    Offset(segPts[0], segPts[1]),
                    Offset(segPts[2], segPts[3]),
                    strokeWidth = 1f,
                )
            }
            gx += stepX
        }
        val stepZ = max(1, sim.sizeZ / 48)
        var gz = -6
        while (gz <= sim.sizeZ + 6) {
            if (clipGrid(
                    -6f, gz.toFloat(),
                    sim.sizeX + 6f, gz.toFloat(),
                )
            ) {
                drawLine(
                    gridColor,
                    Offset(segPts[0], segPts[1]),
                    Offset(segPts[2], segPts[3]),
                    strokeWidth = 1f,
                )
            }
            gz += stepZ
        }

        var faceCount = 0
        fun addCube(
            bx: Int, by: Int, bz: Int, base: Color, stroke: Boolean,
        ) {
            // 整块在近平面后或视距外快速跳过（块心距离）
            val ccx = bx + 0.5f - ex
            val ccy = by + 0.5f - ey
            val ccz = bz + 0.5f - ez
            val distSq = ccx * ccx + ccy * ccy + ccz * ccz
            val maxDist = FP_VIEW_RADIUS + 1f
            if (distSq > maxDist * maxDist && !stroke) return
            for (c in 0 until 8) {
                val corner = FP_CORNERS[c]
                camInto(
                    proj, c * 3,
                    bx + corner[0], by + corner[1], bz + corner[2],
                )
            }
            for (fi in 0 until 6) {
                // 背面剔除（面平面判定）：眼在面外侧才可见。
                // 不用屏幕叉积——旧面表绕序非一致外向（南北面
                // 同向），叉积在第一人称下会误画背面
                val faceVisible = when (fi) {
                    0 -> ey > by + 1f // 顶
                    1 -> ey < by.toFloat() // 底
                    2 -> ez < bz.toFloat() // 北
                    3 -> ez > bz + 1f // 南
                    4 -> ex < bx.toFloat() // 西
                    else -> ex > bx + 1f // 东
                }
                if (!faceVisible) continue
                val idx = FP_FACE_IDX[fi]
                // 面 4 点入 clipIn，Sutherland–Hodgman 裁 z>=NEAR
                val inCount = 4
                for (k in 0 until 4) {
                    val p = idx[k] * 3
                    clipIn[k * 3] = proj[p]
                    clipIn[k * 3 + 1] = proj[p + 1]
                    clipIn[k * 3 + 2] = proj[p + 2]
                }
                var outCount = 0
                for (k in 0 until inCount) {
                    val cur = k * 3
                    val prev = ((k + inCount - 1) % inCount) * 3
                    val curIn = clipIn[cur + 2] >= FP_NEAR
                    val prevIn = clipIn[prev + 2] >= FP_NEAR
                    if (curIn != prevIn) {
                        val t = (FP_NEAR - clipIn[prev + 2]) /
                            (clipIn[cur + 2] - clipIn[prev + 2])
                        val o = outCount * 3
                        clipOut[o] = clipIn[prev] +
                            (clipIn[cur] - clipIn[prev]) * t
                        clipOut[o + 1] = clipIn[prev + 1] +
                            (clipIn[cur + 1] - clipIn[prev + 1]) * t
                        clipOut[o + 2] = FP_NEAR
                        outCount++
                    }
                    if (curIn) {
                        val o = outCount * 3
                        clipOut[o] = clipIn[cur]
                        clipOut[o + 1] = clipIn[cur + 1]
                        clipOut[o + 2] = clipIn[cur + 2]
                        outCount++
                    }
                }
                if (outCount < 3) continue
                val face = if (faceCount < facePool.size) {
                    facePool[faceCount]
                } else {
                    FpFace().also { facePool.add(it) }
                }
                var depthSum = 0f
                for (k in 0 until outCount) {
                    val p = k * 3
                    val z = clipOut[p + 2]
                    face.pts[k * 2] =
                        halfW + clipOut[p] / z * focal
                    face.pts[k * 2 + 1] =
                        halfH - clipOut[p + 1] / z * focal
                    depthSum += z
                }
                face.count = outCount
                face.depth = depthSum / outCount
                val sh = FP_SHADES[fi]
                val fog = (1f / (1f + face.depth * 0.018f))
                    .coerceIn(0.30f, 1f)
                face.color = Color(
                    (bg.red + (base.red * sh - bg.red) * fog)
                        .coerceAtMost(1f),
                    (bg.green + (base.green * sh - bg.green) * fog)
                        .coerceAtMost(1f),
                    (bg.blue + (base.blue * sh - bg.blue) * fog)
                        .coerceAtMost(1f),
                    base.alpha,
                )
                face.stroke = stroke
                faceCount++
            }
        }

        index.query(ex, ey, ez, FP_VIEW_RADIUS, candidates)
        val stride = max(1, candidates.size / FP_MAX_CUBES)
        var selectedDrawn = false
        var ci = 0
        while (ci < candidates.size) {
            val bi = candidates[ci]
            ci += stride
            val block = sim.blocks[bi]
            val isSel = block.index == selected
            if (isSel) selectedDrawn = true
            // MC 材质 + 逐 tick 点亮余辉（同 iOS）
            val material = if (index.isChain[bi]) {
                FP_CHAIN_COLOR
            } else {
                FP_CMD_COLOR
            }
            val tickNow = state.tickFloat.value
            val activeNow = state.activeIndex.value
            val age = tickNow - block.tick
            val base = when {
                isSel -> Color.White
                block.index == activeNow -> FP_GLOW_COLOR
                activeNow >= 0 && age >= 0f && age < 12f -> {
                    val glow = (1f - age / 12f) * 0.75f
                    Color(
                        material.red + (FP_GLOW_COLOR.red -
                            material.red) * glow,
                        material.green + (FP_GLOW_COLOR.green -
                            material.green) * glow,
                        material.blue + (FP_GLOW_COLOR.blue -
                            material.blue) * glow,
                    )
                }
                activeNow >= 0 && block.tick <= tickNow -> {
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
            addCube(block.x, block.y, block.z, base, isSel)
        }
        // 选中块被抽稀跳过或在视距外时补画（描边恒可见）
        if (selected >= 0 && !selectedDrawn) {
            sim.blocks.getOrNull(selected)?.let {
                addCube(it.x, it.y, it.z, Color.White, true)
            }
        }
        // 按钮（红，克制）；选中时白底红描边
        addCube(
            sim.buttonX, sim.buttonY, sim.buttonZ,
            if (selected == -1) Color.White else FP_BUTTON_COLOR,
            selected == -1,
        )
        // 画家算法：只排本帧用到的池内面片
        java.util.Collections.sort(
            facePool.subList(0, faceCount), FP_FACE_COMPARATOR,
        )
        for (i in 0 until faceCount) {
            val face = facePool[i]
            facePath.reset()
            facePath.moveTo(face.pts[0], face.pts[1])
            for (k in 1 until face.count) {
                facePath.lineTo(face.pts[k * 2], face.pts[k * 2 + 1])
            }
            facePath.close()
            drawPath(facePath, face.color)
            drawPath(
                facePath, Color.Black.copy(alpha = 0.30f),
                style = Stroke(width = 1f),
            )
            var fcx = 0f
            var fcy = 0f
            for (k in 0 until face.count) {
                fcx += face.pts[k * 2]
                fcy += face.pts[k * 2 + 1]
            }
            fcx /= face.count
            fcy /= face.count
            val spread = max(
                kotlin.math.abs(face.pts[0] - fcx),
                kotlin.math.abs(face.pts[1] - fcy),
            )
            if (spread > 14f) {
                facePath.reset()
                for (k in 0 until face.count) {
                    val ix = fcx + (face.pts[k * 2] - fcx) * 0.58f
                    val iy = fcy + (face.pts[k * 2 + 1] - fcy) * 0.58f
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
                facePath.reset()
                facePath.moveTo(face.pts[0], face.pts[1])
                for (k in 1 until face.count) {
                    facePath.lineTo(face.pts[k * 2], face.pts[k * 2 + 1])
                }
                facePath.close()
                drawPath(facePath, FP_BUTTON_COLOR, style = FP_STROKE)
            }
        }
    }
}
