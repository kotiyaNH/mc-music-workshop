package ci.kz.kotiya.midiplayer

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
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
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameMillis
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.graphics.layer.drawLayer
import androidx.compose.ui.graphics.rememberGraphicsLayer
import androidx.compose.ui.input.pointer.changedToDown
import androidx.compose.ui.input.pointer.changedToUp
import androidx.compose.ui.input.pointer.changedToUpIgnoreConsumed
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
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
import ui.feice.mochi.basic.MochiButton
import ui.feice.mochi.basic.MochiButtonDefaults
import ui.feice.mochi.basic.MochiButtonStyle
import ui.feice.mochi.basic.MochiEmptyState
import ui.feice.mochi.shape.MochiCapsule
import ui.feice.mochi.shape.MochiRoundedRectangle
import ci.kz.kotiya.midiplayer.ui2.scrollEdgeFadeVertical
import androidx.compose.foundation.border

/**
 * 工坊 3D 强化（第一人称漫游，独立文件，只新建不改 McSimulator）：
 * 09 编号模块——站在塔外第一人称走动看命令方块塔：左下虚拟摇杆
 * 平移、拖动画布转视角、右下按住 前进/后退/升/降、点选命令方块
 * （或石质按钮）在下方显示其真实命令文本（可选中复制），可飞到此块。
 * 坐标口径与 McSimulator/MusicExporter.buildSimulation 完全一致：
 * 方块 (x,y,z) 占 [x,x+1]×[y,y+1]×[z,z+1]，y 向上，index 即链序。
 *
 * 渲染（26.4.5 MC 原版风）：Canvas 自绘透视投影 + 近平面裁剪
 * + 背面/隐藏面/视锥剔除 + 画家算法；原版配色像素纹理格
 * （命令橙/连锁青/循环紫/石质按钮，近处面画 4×4 纹理格+
 * 内嵌面板+铆钉+确定性像素噪点）、方块面光照（顶亮底暗
 * 南北/东西分档+冷暖色偏）、草方块地面（棋盘草格+网格）、
 * 原版天空（方太阳/月亮+方块云）与线性雾（13 格外渐入地平线）。
 * 流畅优先：空间哈希只查视距内、距离 LOD 确定性哈希稳定抽稀
 * （同块去留不随帧变、不闪烁，选中/当前块恒画）、整景 0.8
 * 降采样录制放大（小画布 1.0）、远面免描边免纹理、面池/Path/
 * 投影缓冲预分配复用、移动帧循环仅有输入且窗口可见时跑、
 * 相机状态在 draw 阶段读 State（逐帧只重绘不重组）。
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
private const val FP_VIEW_RADIUS = 48f

/** 点选射线最远距离（格）：略大于视距，雾里也能点。 */
private const val FP_PICK_RADIUS = 48f

/** 单帧候选预算：超限按确定性哈希稳定抽稀，选中块恒画。 */
private const val FP_MAX_CUBES = 2200

/** 近平面（格）：面片裁剪到此深度外，贴脸/穿块不拉丝。 */
private const val FP_NEAR = 0.12f

/** 移动速度（格/秒），升降为其 0.8 倍。 */
private const val FP_SPEED = 7f

/** 拖动转视角灵敏度（弧度/像素）。 */
private const val FP_LOOK_SENS = 0.0075f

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

// 方块面光照（原版口径）：顶 1.0 / 底 0.5 / 南北 0.8 档 /
// 东西 0.6 档，再叠太阳方向微差（南亮北暗、东亮西暗）。
private val FP_SHADES = floatArrayOf(1.0f, 0.50f, 0.72f, 0.88f, 0.56f, 0.66f)
// 冷暖色偏：顶/南面偏暖，北/西面偏冷，模拟日光+天空漫射
private val FP_TINT_R = floatArrayOf(1.05f, 0.96f, 0.94f, 1.04f, 0.95f, 1.0f)
private val FP_TINT_G = floatArrayOf(1.0f, 0.98f, 0.98f, 1.0f, 0.98f, 1.0f)
private val FP_TINT_B = floatArrayOf(0.93f, 1.02f, 1.06f, 0.95f, 1.05f, 1.0f)
// MC 原版材质：命令方块橙/连锁青/循环紫/石质按钮灰/点亮黄白
private val FP_CMD_COLOR = Color(0xFFC46A1B)
private val FP_CHAIN_COLOR = Color(0xFF27876F)
private val FP_REPEAT_COLOR = Color(0xFF7D3C98)
private val FP_GLOW_COLOR = Color(0xFFFFF2BF)
private val FP_BUTTON_COLOR = Color(0xFF7F7F7F)
private val FP_SELECT_STROKE = Color(0xFFC65B5B)
// 材质种类：0 命令 1 连锁 2 循环 3 按钮
private const val FP_KIND_BUTTON = 3
private val FP_STROKE = Stroke(width = 2.5f)
private val FP_RIVET_UV = floatArrayOf(0.125f, 0.875f)
private val FP_BG_DARK = Color(0xFF101014)
private val FP_BG_LIGHT = Color(0xFFF2F2F4)

/** 可复用面片：裁剪后最多 5 顶点，预留 6；字段原地改写跨帧复用。 */
private class FpFace {
    var depth = 0f
    var count = 0

    /** 屏幕坐标 x/y 交错：五平面裁剪后最多 9 点。 */
    val pts = FloatArray(18)
    var color: Color = Color.Black
    var stroke = false

    /** 纹理细节档：0 纯色（远）1 纹理格 2 纹理格+面板铆钉。 */
    var detail = 0
    var kind = 0

    /** 确定性像素噪点种子（块下标），同块同面恒定不闪烁。 */
    var seed = 0
}

/** 确定性哈希到 [0,1)：LOD 抽稀/像素噪点共用，同种子恒定。 */
private fun fpHash01(seed: Int, salt: Int): Float {
    var h = seed * 374761393 + salt * 668265263
    h = (h xor (h ushr 13)) * 1274126177
    return ((h ushr 8) and 0xFFFF) / 65535f
}

private val FP_FACE_COMPARATOR = Comparator<FpFace> { a, b ->
    val byDepth = b.depth.compareTo(a.depth)
    // 等深（共面相邻面）按种子定序，帧间不跳变
    if (byDepth != 0) byDepth else a.seed.compareTo(b.seed)
}

/**
 * 空间哈希（格长 16）：整塔再大，每帧/每次点选只碰眼位附近桶，
 * 不全表扫描（命令块上限 15 万）。chain 判定一并预计算，
 * 不在每帧对每块做字符串 contains。
 */
/** 可复用 Int 缓冲：候选下标不装箱、跨帧复用。 */
private class FpIntBuffer {
    var arr = IntArray(1024)
        private set
    var size = 0
        private set

    fun clear() {
        size = 0
    }

    fun add(v: Int) {
        if (size == arr.size) arr = arr.copyOf(arr.size * 2)
        arr[size++] = v
    }
}

private class FpSpatialIndex(sim: Simulation) {
    val isChain = BooleanArray(sim.blocks.size) {
        sim.blocks[it].blockName.contains("chain")
    }

    /** 材质种类预计算：0 命令橙 1 连锁青 2 循环紫。 */
    val kind = ByteArray(sim.blocks.size) {
        val name = sim.blocks[it].blockName
        (when {
            name.contains("repeating") -> 2
            name.contains("chain") -> 1
            else -> 0
        }).toByte()
    }

    // 坐标数组：query 距离预过滤不碰 SimBlock 对象
    private val xs = IntArray(sim.blocks.size) { sim.blocks[it].x }
    private val ys = IntArray(sim.blocks.size) { sim.blocks[it].y }
    private val zs = IntArray(sim.blocks.size) { sim.blocks[it].z }

    /** 占用集（隐藏面剔除）：排序 LongArray + 二分，零装箱。 */
    private val occupied: LongArray = run {
        val arr = LongArray(sim.blocks.size + 1)
        for ((i, b) in sim.blocks.withIndex()) arr[i] = pack(b.x, b.y, b.z)
        arr[sim.blocks.size] = pack(sim.buttonX, sim.buttonY, sim.buttonZ)
        arr.sort()
        arr
    }

    fun isOccupied(x: Int, y: Int, z: Int): Boolean =
        occupied.binarySearch(pack(x, y, z)) >= 0

    private fun pack(x: Int, y: Int, z: Int): Long =
        ((x + 1_000_000).toLong() shl 42) or
            ((y + 1_000_000).toLong() shl 21) or
            (z + 1_000_000).toLong()

    private val buckets = HashMap<Long, IntArray>()

    init {
        val tmp = HashMap<Long, MutableList<Int>>()
        for ((i, b) in sim.blocks.withIndex()) {
            val key = key(cellOf(b.x), cellOf(b.y), cellOf(b.z))
            tmp.getOrPut(key) { ArrayList() }.add(i)
        }
        for ((k, v) in tmp) buckets[k] = v.toIntArray()
    }

    /**
     * 半径内候选写入 out：格长 8 + 平方距离预过滤，
     * 桶内远块不进候选（旧版整桶塞入虚高候选触发过度抽稀）。
     */
    fun query(
        x: Float, y: Float, z: Float, radius: Float,
        out: FpIntBuffer,
    ): FpIntBuffer {
        out.clear()
        val maxDist = radius + 1f
        val maxDistSq = maxDist * maxDist
        val x0 = cellOf(floor(x - radius).toInt())
        val x1 = cellOf(floor(x + radius).toInt())
        val y0 = cellOf(floor(y - radius).toInt())
        val y1 = cellOf(floor(y + radius).toInt())
        val z0 = cellOf(floor(z - radius).toInt())
        val z1 = cellOf(floor(z + radius).toInt())
        for (cx in x0..x1) for (cy in y0..y1) for (cz in z0..z1) {
            val arr = buckets[key(cx, cy, cz)] ?: continue
            for (i in arr) {
                val dx = xs[i] + 0.5f - x
                val dy = ys[i] + 0.5f - y
                val dz = zs[i] + 0.5f - z
                if (dx * dx + dy * dy + dz * dz <= maxDistSq) {
                    out.add(i)
                }
            }
        }
        return out
    }

    private fun cellOf(v: Int): Int = Math.floorDiv(v, CELL)

    private fun key(cx: Int, cy: Int, cz: Int): Long =
        ((cx + 2048).toLong() shl 42) or
            ((cy + 2048).toLong() shl 21) or
            (cz + 2048).toLong()

    private companion object {
        const val CELL = 8
    }
}

/**
 * 第一人称相机状态：眼位/朝向/摇杆/按住键/选中块全是 snapshot
 * State，Canvas 在 draw 阶段读、HUD 与信息区叶子读，移动逐帧
 * 不重组模块。朝向约定（与 iOS 一致）：yaw=0 朝 +Z，增大向右转
 * （朝 -X）；pitch>0 抬头。前向 f=(-sinYaw·cosPitch, sinPitch,
 * cosYaw·cosPitch)，右向 r=(-cosYaw,0,-sinYaw)，上向 u=r×f。
 * selectedIndex：-2 无选中，-1 石质按钮，>=0 为 SimBlock.index。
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
        // 出生钳在视距内：大塔出生看不见/首次移动瞬移
        // fit bounds：距离同时按占地与塔高算（垂直视场
        // 约 61°，整高入框需 dist>=0.85*sizeY，取 0.9
        // 留边），旧版只看占地且钳 44 格，高塔上下被
        // 视距/视锥裁成一片。视距随眼位动态放宽（绘制处）。
        val dist = max(
            12f,
            max(
                max(sim.sizeX, sim.sizeZ) * 0.9f,
                sim.sizeY * 0.9f,
            ),
        )
        eyeX.value = sim.sizeX / 2f
        eyeY.value = max(3f, sim.sizeY / 2f + 2f)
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
        val margin = max(40f, sim.sizeY * 0.95f)
        eyeX.value = (eyeX.value + vx * dtSec)
            .coerceIn(-margin, sim.sizeX + margin)
        eyeZ.value = (eyeZ.value + vz * dtSec)
            .coerceIn(-margin, sim.sizeZ + margin)
        eyeY.value = (eyeY.value + vertical * FP_SPEED * 0.8f * dtSec)
            .coerceIn(0.4f, sim.sizeY + margin)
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
            ex, ey, ez, FP_PICK_RADIUS, FpIntBuffer(),
        )
        var bestT = Float.POSITIVE_INFINITY
        var best = -2
        for (ci in 0 until candidates.size) {
            val b = sim.blocks[candidates.arr[ci]]
            val t = rayAabb(
                ex, ey, ez, dx, dy, dz,
                b.x.toFloat(), b.y.toFloat(), b.z.toFloat(),
            ) ?: continue
            // 点选半径钳制：不选雾外/视距外块
            if (t <= FP_PICK_RADIUS && t < bestT) {
                bestT = t
                best = b.index
            }
        }
        rayAabb(
            ex, ey, ez, dx, dy, dz,
            sim.buttonX.toFloat(), sim.buttonY.toFloat(),
            sim.buttonZ.toFloat(),
        )?.let { t ->
            if (t <= FP_PICK_RADIUS && t < bestT) {
                bestT = t
                best = -1
            }
        }
        if (best == -2) {
            // 兜底：块心投影离触点最近且在 30px 内
            var bestDist = 30f
            for (ci in 0 until candidates.size) {
                val b = sim.blocks[candidates.arr[ci]]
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
            // 空态/错误/构建中：MochiEmptyState，原文案
            // 全保留在标题或说明，读屏 polite 播报
            MochiEmptyState(
                title = when {
                    placeholderIsError -> "3D 漫游不可用"
                    placeholder == "模拟构建中…" -> placeholder
                    else -> "尚未选曲"
                },
                message = if (placeholder == "模拟构建中…") {
                    null
                } else {
                    placeholder
                },
                modifier = Modifier.semantics {
                    liveRegion = LiveRegionMode.Polite
                    contentDescription = placeholder
                },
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
                    .padding(16.dp),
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
                Column(Modifier.weight(1f).fillMaxWidth()) {
                    McSimulator3DContent(sim, full = true)
                }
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
                // 封顶约 30fps（同 iOS 3D 模拟器 1/30）：
                // 旧版全刷新率逐帧步进+整幅 3D 重绘；
                // dt 按墙钟算，移动速度/点亮进度不变。
                if (lastMs >= 0 && frameMs - lastMs < 33L) {
                    return@withFrameMillis
                }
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
                        // 二分找当前 tick 的最后一块，不假设
                        // index==下标
                        var lo = 0
                        var hi = sim.blocks.size - 1
                        var ans = -1
                        while (lo <= hi) {
                            val mid = (lo + hi) ushr 1
                            if (sim.blocks[mid].tick <=
                                state.tickFloat.value
                            ) {
                                ans = mid; lo = mid + 1
                            } else {
                                hi = mid - 1
                            }
                        }
                        state.activeIndex.value =
                            if (ans >= 0) sim.blocks[ans].index else -1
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

    Column(
        if (full) Modifier.fillMaxSize() else Modifier.fillMaxWidth(),
    ) {
    Row(
        Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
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
    // 全屏画布吃剩余高（封顶 640）：旧按屏高 68% 再叠
    // 说明/播放/选中区，总高超屏、横屏底部控制在屏外。
    Box(
        Modifier.fillMaxWidth()
            .then(
                if (full) {
                    Modifier.weight(1f).heightIn(max = 640.dp)
                } else {
                    Modifier.height(280.dp)
                },
            )
            .clip(MochiRoundedRectangle(16.dp))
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
            verticalArrangement = Arrangement.spacedBy(8.dp),
            horizontalAlignment = Alignment.End,
        ) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                FpHoldPill("升") { state.holdUp.value = it }
                FpHoldPill("降") { state.holdDown.value = it }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                FpHoldPill("前进") { state.holdFwd.value = it }
                FpHoldPill("后退") { state.holdBack.value = it }
            }
        }
    }
    if (!full) {
        Spacer(Modifier.height(4.dp))
        Text(
            "左摇杆走动 · 拖动转视角 · 按住前进/后退/升/降 · " +
                "点选方块看命令 · 橙=命令 青=连锁 紫=循环 灰=石质按钮",
            color = Win.TextDim, fontSize = 11.sp,
            modifier = Modifier.fillMaxWidth(),
        )
    }
    Spacer(Modifier.height(8.dp))
    Row(
        Modifier.fillMaxWidth(),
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
        FpTickText(state = state, totalTicks = sim.totalTicks)
    }
    Spacer(Modifier.height(8.dp))
    FpSelectedInfo(sim = sim, state = state, compact = full)
    }
}

/** tick 文字叶子：逐帧只重组这一行，不连带整个 Content。 */
@Composable
private fun FpTickText(state: McFp3DState, totalTicks: Int) {
    Text(
        "tick ${state.tickFloat.value.toInt()} / $totalTicks",
        color = Win.TextDim, fontSize = 11.sp,
        fontFamily = FontFamily.Monospace,
    )
}

/**
 * 第一人称小胶囊（点击型）：MochiButton 小档换芯
 * （高 44 达最小热区，旧 32 难按），玻璃底透画布保留。
 * 无防连点守卫：复位/播放/飞到此块连点与旧版一致。
 */
@Composable
private fun FpPill(label: String, onClick: () -> Unit) {
    MochiButton(
        onClick = onClick,
        modifier = Modifier.height(44.dp)
            .widthIn(min = 44.dp)
            .semantics(mergeDescendants = true) {
                contentDescription = label
            },
        style = MochiButtonStyle.Glass,
        colors = MochiButtonDefaults.colors(
            MochiButtonStyle.Glass,
        ).copy(
            container = Win.BarGlass,
            content = Win.TextMain,
            outline = Win.GlassHighlight,
        ),
        contentPadding = PaddingValues(
            horizontal = 12.dp, vertical = 0.dp,
        ),
        minHeight = 44.dp,
    ) {
        Text(
            label, color = Win.TextMain, fontSize = 12.sp,
            fontWeight = FontWeight.Bold, maxLines = 1,
        )
    }
}

/**
 * 玻璃胶囊按住按钮：手势原样保留（库无按住型按钮），
 * 按下置 true、抬起/取消置 false，供前进/后退/升/降
 * 持续移动；换皮为按下反色，补按钮语义与按住状态，
 * 销毁时兜底置 false 不留 stuck 输入。回调走
 * rememberUpdatedState，换塔不串旧状态也不重启手势。
 */
@Composable
private fun FpHoldPill(label: String, onHold: (Boolean) -> Unit) {
    var pressed by remember { mutableStateOf(false) }
    val currentOnHold by rememberUpdatedState(onHold)
    DisposableEffect(Unit) {
        onDispose { currentOnHold(false) }
    }
    Box(
        Modifier.clip(MochiCapsule)
            .background(Win.GlassFill)
            .background(
                if (pressed) {
                    Win.Accent.copy(alpha = 0.38f)
                } else {
                    Win.BarGlass
                },
            )
            .border(1.dp, Win.GlassHighlight, MochiCapsule)
            .semantics(mergeDescendants = true) {
                contentDescription = "按住$label"
                role = Role.Button
                stateDescription = if (pressed) {
                    "按住中"
                } else {
                    "未按住"
                }
            }
            .pointerInput(label) {
                awaitPointerEventScope {
                    while (true) {
                        val down = awaitPointerEvent().changes
                            .firstOrNull { it.changedToDown() }
                            ?: continue
                        down.consume()
                        pressed = true
                        currentOnHold(true)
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
                        pressed = false
                        currentOnHold(false)
                    }
                }
            }
            .heightIn(min = 44.dp)
            .padding(horizontal = 16.dp, vertical = 12.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            label,
            color = Win.TextMain,
            fontSize = 12.sp,
            fontWeight = FontWeight.Bold, maxLines = 1,
        )
    }
}

/**
 * 虚拟摇杆：手势原样保留（库无摇杆），拖动方向即走动
 * 方向（上=前进），松手归零回中；换皮为玻璃底盘+
 * 实心摇杆头+中心点，补读屏说明。摇杆头偏移在
 * layout 阶段读 State，拖动不重组（语义不读偏移值）。
 */
@Composable
private fun FpJoystick(state: McFp3DState, modifier: Modifier) {
    Box(
        modifier.size(112.dp)
            .clip(CircleShape)
            .background(Win.BarGlass)
            .semantics(mergeDescendants = true) {
                contentDescription =
                    "虚拟摇杆，拖动走动，上为前进，松手归零"
            }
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
                .background(Win.SelectedBg),
            contentAlignment = Alignment.Center,
        ) {
            Box(
                Modifier.size(6.dp)
                    .clip(CircleShape)
                    // mono 摇杆头为浅强调底，中心点换配字色
                    .background(
                    Ui2AccentStore.monoOr(
                        Win.TextMain, Win.OnAccent,
                    ),
                ),
            )
        }
    }
}

/** 坐标 HUD 叶子：眼位 + 朝向角，移动时只重组这一小块。 */
@Composable
private fun FpHud(state: McFp3DState, modifier: Modifier) {
    val deg = ((state.yaw.value * 180f / Math.PI.toFloat()) % 360f +
        360f) % 360f
    Box(
        modifier.clip(MochiCapsule)
            .background(Win.BarGlass)
            .padding(horizontal = 12.dp, vertical = 4.dp),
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
private fun FpSelectedInfo(
    sim: Simulation,
    state: McFp3DState,
    compact: Boolean = false,
) {
    val sel = state.selectedIndex.value
    val block: SimBlock? = if (sel >= 0) {
        sim.blocks.getOrNull(sel)
    } else {
        null
    }
    Column(
        Modifier.fillMaxWidth()
            .then(
                if (compact) {
                    // 全屏矮高：选中卡限高内滚，不把播放行挤出屏
                    Modifier.heightIn(max = 112.dp)
                        .scrollEdgeFadeVertical()
                } else {
                    Modifier
                },
            )
            .clip(MochiRoundedRectangle(16.dp))
            .background(Win.ButtonBg)
            .padding(12.dp),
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
                maxLines = if (compact) 2 else 6,
                overflow = TextOverflow.Ellipsis,
            )
        }
        if (sel != -2) {
            Spacer(Modifier.height(8.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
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
 * 绘制：原版天空/草地 + 视距内方块面片（近平面裁剪多边形
 * + 背面/隐藏面/视锥剔除 + 纹理格 + 光照雾 + 画家排序），
 * 整景 0.8 降采样录制后放大绘制。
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
    val clipIn = remember { FloatArray(36) } // 裁剪乒乓缓冲（12 点）
    val clipOut = remember { FloatArray(36) }
    val segPts = remember { FloatArray(6) } // 网格线两端相机空间
    val candidates = remember { FpIntBuffer() }
    val visible = remember { ArrayList<Int>(512) }
    // 本帧实际绘制的块坐标集：隐藏面只对已绘邻块剔除，
    // 预算/视锥外邻块不误杀（旧版按全占用集剔除，
    // 邻块被抽稀后留下透空破碎面）
    val drawnSet = remember { HashSet<Long>(2048) }
    val renderLayer = rememberGraphicsLayer()
    val quadPt = remember { FloatArray(2) } // 纹理格双线性点
    val skyBrush = remember(dark) {
        androidx.compose.ui.graphics.Brush.verticalGradient(
            listOf(
                if (dark) Color(0xFF050510) else Color(0xFF77A4FF),
                if (dark) Color(0xFF1B2A4A) else Color(0xFFC0D8FF),
            ),
        )
    }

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
                        } else if (
                            change.changedToUpIgnoreConsumed()
                        ) {
                            // 抬起/取消都退出循环(库无
                            // OrCanceled 版扩展);仅未消费
                            // 真抬起拣选，父级抢走手势的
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
                                // slop 累积位移整段补回：过阈值
                                // 首帧视角跟到手指，不丢 slop
                                // 距离、不滞后一截
                                val total = change.position - startPos
                                state.look(total.x, total.y)
                                change.consume()
                            } else if (dragging) {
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
        val viewW = size.width
        val viewH = size.height
        val focal = viewH * FP_FOCAL_K
        val halfW = viewW / 2f
        val halfH = viewH / 2f
        val tanHalfW = halfW / focal
        val tanHalfH = halfH / focal
        // 动态视距：眼位退到 fit 距离时整塔都在半径内，
        // 不再被固定 48 格裁掉上下；近处仍 48 保帧率
        val centerDist = kotlin.math.sqrt(
            (ex - sim.sizeX / 2f) * (ex - sim.sizeX / 2f) +
                (ey - sim.sizeY / 2f) * (ey - sim.sizeY / 2f) +
                (ez - sim.sizeZ / 2f) * (ez - sim.sizeZ / 2f),
        )
        val halfDiag = 0.5f * kotlin.math.sqrt(
            (sim.sizeX * sim.sizeX + sim.sizeY * sim.sizeY +
                sim.sizeZ * sim.sizeZ).toFloat(),
        )
        val viewRadius = max(
            FP_VIEW_RADIUS, centerDist + halfDiag,
        )
        // 降采样（流畅优先）：整景录到 0.8 倍图层再放大，
        // 填充率省约 36%，像素纹理风下柔化无感；小画布
        // 本就便宜，1.0 直绘保锐利。几何全按 viewW/viewH
        // 算，录制层内只做 scale 变换。
        val renderScale = if (min(viewW, viewH) < 420f) 1f else 0.8f
        renderLayer.record(
            density = this,
            layoutDirection = layoutDirection,
            size = IntSize(
                (viewW * renderScale).roundToInt().coerceAtLeast(1),
                (viewH * renderScale).roundToInt().coerceAtLeast(1),
            ),
        ) {
        withTransform({
            scale(renderScale, renderScale, Offset.Zero)
        }) {
        // 雾化目标 = 原版天空地平线/雾色
        val bg = if (dark) Color(0xFF1B2A4A) else Color(0xFFC0D8FF)
        // 原版天空渐变：天顶蓝 -> 地平线雾色（夜：深蓝黑）
        drawRect(brush = skyBrush, size = Size(viewW, viewH))
        // 方太阳/方月亮（原版）：固定世界方向投影，屏幕外不画
        run {
            val sunX = 0.45f; val sunY = 0.72f; val sunZ = 0.35f
            val dirX = if (dark) -sunX else sunX
            val dirY = sunY
            val dirZ = if (dark) -sunZ else sunZ
            val camX = dirX * rx + dirZ * rz
            val camY = dirX * ux + dirY * uy + dirZ * uz
            val camZ = dirX * fx + dirY * fy + dirZ * fz
            if (camZ > 0.25f) {
                val sx = halfW + camX / camZ * focal
                val sy2 = halfH - camY / camZ * focal
                val half = focal * 0.055f
                if (sx > -half * 3 && sx < viewW + half * 3 &&
                    sy2 > -half * 3 && sy2 < viewH + half * 3
                ) {
                    drawRect(
                        color = (if (dark) Color(0xFFD8E2F2)
                        else Color(0xFFFFF3B0)).copy(alpha = 0.28f),
                        topLeft = Offset(sx - half * 1.9f, sy2 - half * 1.9f),
                        size = Size(half * 3.8f, half * 3.8f),
                    )
                    drawRect(
                        color = if (dark) Color(0xFFE8EEF8)
                        else Color(0xFFFFF8D6),
                        topLeft = Offset(sx - half, sy2 - half),
                        size = Size(half * 2, half * 2),
                    )
                }
            }
        }
        // 方块云（原版像素云）：确定性位置随 yaw 视差漂移，
        // 矩形拼块，夜里压暗；只画 8 朵零分配
        run {
            val cloudColor = (if (dark) Color(0xFF2A3550)
            else Color.White).copy(alpha = if (dark) 0.55f else 0.62f)
            val yawPx = state.yaw.value * focal * 0.9f
            val pitchPx = state.pitch.value * focal * 0.7f
            for (i in 0 until 8) {
                val span = viewW + 360f
                var cx = (i * 263f - yawPx) % span
                if (cx < 0f) cx += span
                cx -= 180f
                val cyy = viewH * (0.05f + (i % 3) * 0.075f) +
                    pitchPx + (i % 2) * 9f
                if (cyy < -30f || cyy > viewH * 0.55f) continue
                val cw = 84f + (i % 4) * 46f
                val ch = 13f + (i % 3) * 4f
                drawRect(cloudColor, Offset(cx, cyy), Size(cw, ch))
                drawRect(
                    cloudColor,
                    Offset(cx + cw * 0.22f, cyy - ch * 0.75f),
                    Size(cw * 0.5f, ch * 0.75f),
                )
                drawRect(
                    cloudColor,
                    Offset(cx + cw * 0.55f, cyy + ch * 0.7f),
                    Size(cw * 0.38f, ch * 0.6f),
                )
            }
        }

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

        // 五平面裁剪（近平面 + 左右上下视锥，Sutherland–
        // Hodghman 乒乓缓冲）：输入先写入 clipIn，返回裁后
        // 点数，结果在 clipSrc。只裁近平面时贴脸面顶点投影
        // 到画布外数千像素，填充拉丝/破碎；裁到视锥内后
        // 屏幕坐标恒在画布（+8px 描边余量）内。
        var clipSrc = clipIn
        var clipDst = clipOut
        val clipTanW = tanHalfW + 8f / focal
        val clipTanH = tanHalfH + 8f / focal
        fun clipFrustum(count0: Int): Int {
            clipSrc = clipIn
            clipDst = clipOut
            var count = count0
            for (plane in 0 until 5) {
                if (count == 0) break
                // 平面 a·x+b·y+c·z <= d 为内侧
                val a: Float
                val b: Float
                val c: Float
                val d: Float
                when (plane) {
                    0 -> { a = 0f; b = 0f; c = -1f; d = -FP_NEAR }
                    1 -> { a = 1f; b = 0f; c = -clipTanW; d = 0f }
                    2 -> { a = -1f; b = 0f; c = -clipTanW; d = 0f }
                    3 -> { a = 0f; b = 1f; c = -clipTanH; d = 0f }
                    else -> { a = 0f; b = -1f; c = -clipTanH; d = 0f }
                }
                var out = 0
                for (k in 0 until count) {
                    val cur = k * 3
                    val prev = ((k + count - 1) % count) * 3
                    val curS = d - (a * clipSrc[cur] +
                        b * clipSrc[cur + 1] + c * clipSrc[cur + 2])
                    val prevS = d - (a * clipSrc[prev] +
                        b * clipSrc[prev + 1] +
                        c * clipSrc[prev + 2])
                    if ((curS >= 0f) != (prevS >= 0f)) {
                        val t = prevS / (prevS - curS)
                        val o = out * 3
                        clipDst[o] = clipSrc[prev] +
                            (clipSrc[cur] - clipSrc[prev]) * t
                        clipDst[o + 1] = clipSrc[prev + 1] +
                            (clipSrc[cur + 1] - clipSrc[prev + 1]) * t
                        clipDst[o + 2] = clipSrc[prev + 2] +
                            (clipSrc[cur + 2] - clipSrc[prev + 2]) * t
                        out++
                    }
                    if (curS >= 0f) {
                        val o = out * 3
                        clipDst[o] = clipSrc[cur]
                        clipDst[o + 1] = clipSrc[cur + 1]
                        clipDst[o + 2] = clipSrc[cur + 2]
                        out++
                    }
                }
                count = out
                val tmp = clipSrc
                clipSrc = clipDst
                clipDst = tmp
            }
            return count
        }
        fun packCoord(x: Int, y: Int, z: Int): Long =
            ((x + 1_000_000).toLong() shl 42) or
                ((y + 1_000_000).toLong() shl 21) or
                (z + 1_000_000).toLong()

        // 地面网格：占地范围内的线，近平面裁剪后投影；
        // 占地大时抽稀到约 48 条/向，保帧率
        // 草地网格线：深绿半透明，贴原版草方块描边
        val gridColor = (if (dark) Color(0xFF0E1F10)
        else Color(0xFF3E6B2E)).copy(alpha = 0.35f)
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
        // 草方块地面（原版）：占地外扩 6 格，近平面裁剪后
        // 填充（旧版四角任一在近平面后整片地面消失，贴地
        // 飞时地面闪没）；眼位半径 7 格内叠棋盘草格像素感，
        // 远处靠网格线+雾收尾。草色平原生物群系顶面色。
        run {
            val gm = 6f
            val gx0 = -gm; val gz0 = -gm
            val gx1 = sim.sizeX + gm; val gz1 = sim.sizeZ + gm
            camInto(clipIn, 0, gx0, 0f, gz0)
            camInto(clipIn, 3, gx1, 0f, gz0)
            camInto(clipIn, 6, gx1, 0f, gz1)
            camInto(clipIn, 9, gx0, 0f, gz1)
            val groundCount = clipFrustum(4)
            if (groundCount >= 3) {
                facePath.reset()
                for (k in 0 until groundCount) {
                    val pp = k * 3
                    val sx = halfW + clipSrc[pp] / clipSrc[pp + 2] * focal
                    val sy3 = halfH -
                        clipSrc[pp + 1] / clipSrc[pp + 2] * focal
                    if (k == 0) facePath.moveTo(sx, sy3)
                    else facePath.lineTo(sx, sy3)
                }
                facePath.close()
                drawPath(
                    facePath,
                    if (dark) Color(0xFF2E4A26)
                    else Color(0xFF79A84B),
                )
            }
            // 棋盘草格：只画奇偶格（底色即另一格），确定性
            // 两档绿交替，半径外不画保帧率
            val cellR = 7
            val cellX0 = max(-6, floor(ex).toInt() - cellR)
            val cellX1 = min(sim.sizeX + 6, floor(ex).toInt() + cellR)
            val cellZ0 = max(-6, floor(ez).toInt() - cellR)
            val cellZ1 = min(sim.sizeZ + 6, floor(ez).toInt() + cellR)
            val grassA = if (dark) Color(0xFF37572E)
            else Color(0xFF8CBC5C)
            val grassB = if (dark) Color(0xFF2A4524)
            else Color(0xFF6E9C42)
            for (cellX in cellX0 until cellX1) {
                for (cellZ in cellZ0 until cellZ1) {
                    if ((cellX + cellZ) % 2 == 0) continue
                    // 逐格五平面裁剪（旧版任一角在近平面后
                    // 整格消失，贴地飞时脚下地面破碎透空）
                    camInto(clipIn, 0, cellX.toFloat(), 0f,
                        cellZ.toFloat())
                    camInto(clipIn, 3, cellX + 1f, 0f,
                        cellZ.toFloat())
                    camInto(clipIn, 6, cellX + 1f, 0f,
                        cellZ + 1f)
                    camInto(clipIn, 9, cellX.toFloat(), 0f,
                        cellZ + 1f)
                    val cellCount = clipFrustum(4)
                    if (cellCount < 3) continue
                    facePath.reset()
                    for (c in 0 until cellCount) {
                        val pp = c * 3
                        val sx = halfW +
                            clipSrc[pp] / clipSrc[pp + 2] * focal
                        val sy3 = halfH -
                            clipSrc[pp + 1] / clipSrc[pp + 2] * focal
                        if (c == 0) facePath.moveTo(sx, sy3)
                        else facePath.lineTo(sx, sy3)
                    }
                    facePath.close()
                    drawPath(
                        facePath,
                        if (fpHash01(cellX * 131 + cellZ, 17) > 0.5f) {
                            grassA
                        } else {
                            grassB
                        },
                    )
                }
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
            kind: Int, seed: Int, force: Boolean = false,
        ) {
            val exempt = stroke || force
            // 整块在近平面后或视距外快速跳过（块心距离）
            val ccx = bx + 0.5f - ex
            val ccy = by + 0.5f - ey
            val ccz = bz + 0.5f - ez
            val distSq = ccx * ccx + ccy * ccy + ccz * ccz
            val maxDist = viewRadius + 1f
            if (distSq > maxDist * maxDist && !exempt) return
            // 视锥剔除（只绘可见层）：块心相机空间在身后或
            // 左右/上下视锥外整块跳过，不做 8 角投影
            if (!exempt) {
                val camCx = ccx * rx + ccz * rz
                val camCy = ccx * ux + ccy * uy + ccz * uz
                val camCz = ccx * fx + ccy * fy + ccz * fz
                if (camCz < -1.2f) return
                if (abs(camCx) > max(camCz, 0f) * tanHalfW + 1.5f ||
                    abs(camCy) > max(camCz, 0f) * tanHalfH + 1.5f
                ) {
                    return
                }
            }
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
                // 隐藏面剔除：只对本帧实际绘制的邻块剔除
                // （或底面贴地）。邻块在预算/视锥外时此面
                // 必须画，否则透过空位看到塔内背面全剔的
                // 空洞，面片破碎悬空；选中块例外保描边。
                if (!stroke) {
                    val hidden = when (fi) {
                        0 -> drawnSet.contains(
                            packCoord(bx, by + 1, bz))
                        1 -> by <= 0 || drawnSet.contains(
                            packCoord(bx, by - 1, bz))
                        2 -> drawnSet.contains(
                            packCoord(bx, by, bz - 1))
                        3 -> drawnSet.contains(
                            packCoord(bx, by, bz + 1))
                        4 -> drawnSet.contains(
                            packCoord(bx - 1, by, bz))
                        else -> drawnSet.contains(
                            packCoord(bx + 1, by, bz))
                    }
                    if (hidden) continue
                }
                val idx = FP_FACE_IDX[fi]
                // 面 4 点入 clipIn，五平面裁剪（近+视锥）
                for (k in 0 until 4) {
                    val pp = idx[k] * 3
                    clipIn[k * 3] = proj[pp]
                    clipIn[k * 3 + 1] = proj[pp + 1]
                    clipIn[k * 3 + 2] = proj[pp + 2]
                }
                // 深度键 = 未裁剪面心深度（4 角均值）：裁剪
                // 顶点落在近平面上会把均值拉近，贴脸面排序
                // 盖过更近的块；面心恒定不受裁剪影响
                val centerDepth = (clipIn[2] + clipIn[5] +
                    clipIn[8] + clipIn[11]) * 0.25f
                val outCount = clipFrustum(4)
                if (outCount < 3) continue
                val face = if (faceCount < facePool.size) {
                    facePool[faceCount]
                } else {
                    FpFace().also { facePool.add(it) }
                }
                var minSx = Float.MAX_VALUE
                var maxSx = -Float.MAX_VALUE
                var minSy = Float.MAX_VALUE
                var maxSy = -Float.MAX_VALUE
                for (k in 0 until outCount) {
                    val pp = k * 3
                    val z = clipSrc[pp + 2]
                    val sx = halfW + clipSrc[pp] / z * focal
                    val sy3 = halfH - clipSrc[pp + 1] / z * focal
                    face.pts[k * 2] = sx
                    face.pts[k * 2 + 1] = sy3
                    if (sx < minSx) minSx = sx
                    if (sx > maxSx) maxSx = sx
                    if (sy3 < minSy) minSy = sy3
                    if (sy3 > maxSy) maxSy = sy3
                }
                // 屏幕外剔除：整面在画布外不入池不排序不画
                if (maxSx < -8f || minSx > viewW + 8f ||
                    maxSy < -8f || minSy > viewH + 8f
                ) {
                    continue
                }
                face.count = outCount
                face.depth = centerDepth
                // 纹理细节分档：近大面全纹理，中面纹理格，
                // 远小面纯色（雾里看不清，省绘制）
                val facePx = focal / max(face.depth, 0.5f)
                face.detail = when {
                    face.depth < 9f && facePx > 52f -> 2
                    face.depth < 17f && facePx > 30f -> 1
                    else -> 0
                }
                face.kind = kind
                face.seed = seed * 6 + fi
                // 光照：面明暗档 × 冷暖色偏 × 确定性像素噪点
                // （±5%，同块同面恒定，像素纹理的粗糙感）
                val sh = FP_SHADES[fi] *
                    (0.95f + fpHash01(seed, fi + 31) * 0.10f)
                // 线性雾：13 格内无雾，13→视距渐入地平线色，
                // 远端保留 12% 材质色不完全消失
                val fogT = ((face.depth - 28f) /
                    (viewRadius - 28f).coerceAtLeast(1f))
                    .coerceIn(0f, 1f)
                val fogKeep = 1f - fogT * fogT * 0.88f
                face.color = Color(
                    (bg.red + (base.red * sh * FP_TINT_R[fi] -
                        bg.red) * fogKeep).coerceIn(0f, 1f),
                    (bg.green + (base.green * sh * FP_TINT_G[fi] -
                        bg.green) * fogKeep).coerceIn(0f, 1f),
                    (bg.blue + (base.blue * sh * FP_TINT_B[fi] -
                        bg.blue) * fogKeep).coerceIn(0f, 1f),
                    base.alpha,
                )
                face.stroke = stroke
                faceCount++
            }
        }

        index.query(ex, ey, ez, viewRadius, candidates)
        // 可见集：距离+视锥过滤后按距离最近优先取预算内
        // 方块（旧版哈希抽稀在塔面随机挖洞，邻面又被隐藏
        // 剔除，整塔破碎悬空）。最近优先保证近景表面完整
        // 闭合，超预算的远块整体不画、由雾收尾；选中/当前
        // 点亮块钉住恒画。tick 状态只读一次。
        val tickNow = state.tickFloat.value
        val activeNow = state.activeIndex.value
        visible.clear()
        drawnSet.clear()
        val maxDistSq = (viewRadius + 1f) *
            (viewRadius + 1f)
        for (ci in 0 until candidates.size) {
            val bi = candidates.arr[ci]
            val block = sim.blocks[bi]
            val forced = block.index == selected ||
                block.index == activeNow
            val dx = block.x + 0.5f - ex
            val dy = block.y + 0.5f - ey
            val dz = block.z + 0.5f - ez
            if (!forced &&
                dx * dx + dy * dy + dz * dz > maxDistSq
            ) {
                continue
            }
            val camCx = dx * rx + dz * rz
            val camCy = dx * ux + dy * uy + dz * uz
            val camCz = dx * fx + dy * fy + dz * fz
            if (!forced && (camCz < -1.2f ||
                    abs(camCx) > max(camCz, 0f) * tanHalfW + 1.5f ||
                    abs(camCy) > max(camCz, 0f) * tanHalfH + 1.5f)
            ) {
                continue
            }
            visible.add(bi)
        }
        if (visible.size > FP_MAX_CUBES) {
            // 距离平方位模式打包进 Long 高位（正浮点位序
            // 与数值序一致），原语排序零装箱；强制块键 0
            val packed = LongArray(visible.size) { i ->
                val bi = visible[i]
                val block = sim.blocks[bi]
                val forced = block.index == selected ||
                    block.index == activeNow
                val dx = block.x + 0.5f - ex
                val dy = block.y + 0.5f - ey
                val dz = block.z + 0.5f - ez
                val distSq = if (forced) {
                    0f
                } else {
                    dx * dx + dy * dy + dz * dz
                }
                (java.lang.Float.floatToRawIntBits(distSq)
                    .toLong() shl 32) or
                    (bi.toLong() and 0xFFFF_FFFFL)
            }
            java.util.Arrays.sort(packed)
            visible.clear()
            for (i in 0 until FP_MAX_CUBES) {
                visible.add((packed[i] and 0xFFFF_FFFFL).toInt())
            }
        }
        var selectedDrawn = false
        var activeDrawn = false
        for (bi in visible) {
            val block = sim.blocks[bi]
            drawnSet.add(packCoord(block.x, block.y, block.z))
            if (block.index == selected) selectedDrawn = true
            if (block.index == activeNow) activeDrawn = true
        }
        drawnSet.add(packCoord(sim.buttonX, sim.buttonY,
            sim.buttonZ))
        if (selected >= 0 && !selectedDrawn) {
            sim.blocks.getOrNull(selected)?.let {
                drawnSet.add(packCoord(it.x, it.y, it.z))
            }
        }
        if (activeNow >= 0 && !activeDrawn) {
            sim.blocks.getOrNull(activeNow)?.let {
                drawnSet.add(packCoord(it.x, it.y, it.z))
            }
        }
        for (bi in visible) {
            val block = sim.blocks[bi]
            val isSel = block.index == selected
            // MC 原版材质 + 逐 tick 点亮余辉
            val kind = index.kind[bi].toInt()
            val material = when (kind) {
                1 -> FP_CHAIN_COLOR
                2 -> FP_REPEAT_COLOR
                else -> FP_CMD_COLOR
            }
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
            addCube(block.x, block.y, block.z, base, isSel, kind, bi)
        }
        // 选中/点亮块在视距/视锥外时补画（恒可见）
        if (selected >= 0 && !selectedDrawn) {
            sim.blocks.getOrNull(selected)?.let {
                addCube(
                    it.x, it.y, it.z, Color.White, true,
                    if (selected in index.kind.indices) {
                        index.kind[selected].toInt()
                    } else {
                        0
                    },
                    selected,
                )
            }
        }
        if (activeNow >= 0 && !activeDrawn &&
            activeNow != selected
        ) {
            sim.blocks.getOrNull(activeNow)?.let {
                addCube(
                    it.x, it.y, it.z, FP_GLOW_COLOR, false,
                    if (activeNow in index.kind.indices) {
                        index.kind[activeNow].toInt()
                    } else {
                        0
                    },
                    activeNow, force = true,
                )
            }
        }
        // 石质按钮（原版灰）；选中时白底红描边
        addCube(
            sim.buttonX, sim.buttonY, sim.buttonZ,
            if (selected == -1) Color.White else FP_BUTTON_COLOR,
            selected == -1, FP_KIND_BUTTON, -1, force = true,
        )
        // 画家算法：只排本帧用到的池内面片
        java.util.Collections.sort(
            facePool.subList(0, faceCount), FP_FACE_COMPARATOR,
        )
        // 纹理格双线性点：面四角 p0-p1 / p3-p2 两边插值
        fun quadInto(face: FpFace, u: Float, v: Float) {
            val x0 = face.pts[0] + (face.pts[2] - face.pts[0]) * u
            val y0 = face.pts[1] + (face.pts[3] - face.pts[1]) * u
            val x1 = face.pts[6] + (face.pts[4] - face.pts[6]) * u
            val y1 = face.pts[7] + (face.pts[5] - face.pts[7]) * u
            quadPt[0] = x0 + (x1 - x0) * v
            quadPt[1] = y0 + (y1 - y0) * v
        }
        for (i in 0 until faceCount) {
            val face = facePool[i]
            facePath.reset()
            facePath.moveTo(face.pts[0], face.pts[1])
            for (k in 1 until face.count) {
                facePath.lineTo(face.pts[k * 2], face.pts[k * 2 + 1])
            }
            facePath.close()
            drawPath(facePath, face.color)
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
            // 边描边只给近/中面：远面描边费绘制又显脏，雾+LOD
            // 下纯色更像原版远景
            if (face.detail > 0) {
                facePath.reset()
                facePath.moveTo(face.pts[0], face.pts[1])
                for (k in 1 until face.count) {
                    facePath.lineTo(
                        face.pts[k * 2], face.pts[k * 2 + 1],
                    )
                }
                facePath.close()
                drawPath(
                    facePath,
                    Color.Black.copy(
                        alpha = if (face.detail == 2) 0.38f else 0.24f,
                    ),
                    style = Stroke(width = 1f),
                )
            }
            // 像素纹理格（原版 16×16 贴图的粗粒度版）：4×4 格
            // 线 + 确定性深浅像素格；近面再加内嵌面板与铆钉，
            // 命令/连锁/循环块靠底色区分、纹理同构
            if (face.detail > 0 && face.count == 4) {
                val lineColor = Color.Black.copy(
                    alpha = if (face.detail == 2) 0.26f else 0.17f,
                )
                for (g in 1..3) {
                    val t = g / 4f
                    quadInto(face, t, 0f)
                    val ax = quadPt[0]; val ay = quadPt[1]
                    quadInto(face, t, 1f)
                    drawLine(
                        lineColor, Offset(ax, ay),
                        Offset(quadPt[0], quadPt[1]), strokeWidth = 1f,
                    )
                    quadInto(face, 0f, t)
                    val bx2 = quadPt[0]; val by2 = quadPt[1]
                    quadInto(face, 1f, t)
                    drawLine(
                        lineColor, Offset(bx2, by2),
                        Offset(quadPt[0], quadPt[1]), strokeWidth = 1f,
                    )
                }
                // 确定性像素格：两格深、一格浅，同面恒定
                for (cell in 0 until 3) {
                    val cu = (fpHash01(face.seed, cell * 3 + 41) * 4f)
                        .toInt().coerceIn(0, 3)
                    val cv = (fpHash01(face.seed, cell * 3 + 42) * 4f)
                        .toInt().coerceIn(0, 3)
                    val u0 = cu / 4f; val v0 = cv / 4f
                    val u1 = u0 + 0.25f; val v1 = v0 + 0.25f
                    facePath.reset()
                    quadInto(face, u0, v0)
                    facePath.moveTo(quadPt[0], quadPt[1])
                    quadInto(face, u1, v0)
                    facePath.lineTo(quadPt[0], quadPt[1])
                    quadInto(face, u1, v1)
                    facePath.lineTo(quadPt[0], quadPt[1])
                    quadInto(face, u0, v1)
                    facePath.lineTo(quadPt[0], quadPt[1])
                    facePath.close()
                    drawPath(
                        facePath,
                        if (cell < 2) {
                            Color.Black.copy(alpha = 0.15f)
                        } else {
                            Color.White.copy(alpha = 0.13f)
                        },
                    )
                }
                if (face.detail == 2) {
                    // 内嵌面板：中央 2×2 格提亮+深描边（命令块
                    // 正面面板感），按钮面板更小
                    val inset = if (face.kind == FP_KIND_BUTTON) {
                        0.34f
                    } else {
                        0.25f
                    }
                    facePath.reset()
                    quadInto(face, inset, inset)
                    facePath.moveTo(quadPt[0], quadPt[1])
                    quadInto(face, 1f - inset, inset)
                    facePath.lineTo(quadPt[0], quadPt[1])
                    quadInto(face, 1f - inset, 1f - inset)
                    facePath.lineTo(quadPt[0], quadPt[1])
                    quadInto(face, inset, 1f - inset)
                    facePath.lineTo(quadPt[0], quadPt[1])
                    facePath.close()
                    drawPath(
                        facePath, Color.White.copy(alpha = 0.16f),
                    )
                    drawPath(
                        facePath, Color.Black.copy(alpha = 0.40f),
                        style = Stroke(width = 1.2f),
                    )
                    // 四角铆钉
                    val rivetR = max(1.4f, spread * 0.045f)
                    for (ru in FP_RIVET_UV) {
                        for (rv in FP_RIVET_UV) {
                            quadInto(face, ru, rv)
                            drawCircle(
                                Color.Black.copy(alpha = 0.38f),
                                radius = rivetR,
                                center = Offset(quadPt[0], quadPt[1]),
                            )
                        }
                    }
                }
            }
            if (face.stroke) {
                facePath.reset()
                facePath.moveTo(face.pts[0], face.pts[1])
                for (k in 1 until face.count) {
                    facePath.lineTo(face.pts[k * 2], face.pts[k * 2 + 1])
                }
                facePath.close()
                drawPath(facePath, FP_SELECT_STROKE, style = FP_STROKE)
            }
        }
        } // withTransform 降采样
        } // renderLayer.record
        withTransform({
            scale(1f / renderScale, 1f / renderScale, Offset.Zero)
        }) {
            drawLayer(renderLayer)
        }
    }
}
