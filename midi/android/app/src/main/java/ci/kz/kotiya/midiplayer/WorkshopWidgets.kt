package ci.kz.kotiya.midiplayer

import android.util.Base64
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ci.kz.kotiya.midiplayer.workshop.CommandSyntax
import ci.kz.kotiya.midiplayer.workshop.Estimate
import ci.kz.kotiya.midiplayer.workshop.ExportOptions
import ci.kz.kotiya.midiplayer.workshop.HIDDEN_BLOCK_PRESETS
import ci.kz.kotiya.midiplayer.workshop.InventoryPreset
import ci.kz.kotiya.midiplayer.workshop.LayoutKind
import ci.kz.kotiya.midiplayer.workshop.MidiEngine
import ci.kz.kotiya.midiplayer.workshop.MidiSong
import ci.kz.kotiya.midiplayer.workshop.MusicExporter
import ci.kz.kotiya.midiplayer.workshop.Sound
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlin.math.roundToInt
// 模块化拆分：自 WorkshopPanel.kt 纯搬移，入口与逻辑不变。

@Composable
internal fun WsSection(
    number: String,
    title: String,
    enterIndex: Int,
    content: @Composable () -> Unit,
) {
    ModuleCard(number, title, enterIndex = enterIndex) {
        content()
    }
}

@Composable
internal fun WsSyntaxCard(
    title: String,
    desc: String,
    selected: Boolean,
    enabled: Boolean,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val pressScale by animateFloatAsState(
        if (pressed && enabled) 0.97f else 1f,
        spring(dampingRatio = 0.6f, stiffness = 600f),
        label = "syntaxScale",
    )
    Column(
        modifier.graphicsLayer {
            scaleX = pressScale
            scaleY = pressScale
        }
            .clip(RoundedCornerShape(16.dp))
            // 选中白卡（深色）/黑卡（浅色）必须配 OnAccent
            // 黑字/白字；旧版用 WsBg=Panel 半透明白字压白卡看不见
            .background(if (selected) Win.Accent else WsPanelHigh)
            .border(
                1.dp,
                if (selected) Win.Accent else WsBorder,
                RoundedCornerShape(16.dp),
            )
            .clickable(
                interactionSource = interaction,
                indication = null,
                enabled = enabled,
            ) { onClick() }
            .padding(horizontal = 12.dp, vertical = 10.dp),
    ) {
        Text(
            (if (selected) "● " else "○ ") + title,
            color = if (selected) Win.OnAccent else WsText,
            fontSize = 14.sp, fontWeight = FontWeight.Bold,
        )
        Spacer(Modifier.height(2.dp))
        Text(
            desc,
            color = if (selected) {
                Win.OnAccent.copy(alpha = 0.82f)
            } else {
                WsDim
            },
            fontSize = 11.sp,
        )
    }
}

@Composable
internal fun WsChip(
    label: String,
    selected: Boolean,
    enabled: Boolean = true,
    onClick: () -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val pressScale by animateFloatAsState(
        if (pressed && enabled) 0.95f else 1f,
        spring(dampingRatio = 0.6f, stiffness = 600f),
        label = "chipScale",
    )
    Box(
        Modifier.graphicsLayer {
            scaleX = pressScale
            scaleY = pressScale
        }
            .clip(RoundedCornerShape(50))
            .background(if (selected) WsGreenSoft else WsPanelHigh)
            .border(
                1.dp,
                WsBorder,
                RoundedCornerShape(50),
            )
            .clickable(
                interactionSource = interaction,
                indication = null,
                enabled = enabled,
            ) { onClick() }
            .padding(horizontal = 14.dp, vertical = 10.dp),
    ) {
        Text(
            label,
            color = if (!enabled) WsDim else WsText,
            fontWeight = if (selected) FontWeight.Bold else FontWeight.Normal,
            fontSize = 13.sp,
        )
    }
}

@Composable
internal fun WsExportButton(
    label: String,
    desc: String = "",
    enabled: Boolean,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val pressScale by animateFloatAsState(
        if (pressed && enabled) 0.98f else 1f,
        spring(dampingRatio = 0.6f, stiffness = 600f),
        label = "exportScale",
    )
    Box(
        modifier.graphicsLayer {
            scaleX = pressScale
            scaleY = pressScale
        }
            .clip(RoundedCornerShape(14.dp))
            .background(WsPanelHigh)
            .border(1.dp, WsBorder, RoundedCornerShape(14.dp))
            .clickable(
                interactionSource = interaction,
                indication = null,
                enabled = enabled,
            ) { onClick() }
            .padding(horizontal = 12.dp, vertical = 10.dp),
    ) {
        Row(
            Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(7.dp),
        ) {
            Box(
                Modifier.size(6.dp).background(
                    if (enabled) WsText else WsDim.copy(alpha = 0.4f),
                    CircleShape,
                ),
            )
            Column(Modifier.weight(1f)) {
                Text(
                    label,
                    color = if (enabled) WsText else WsDim,
                    fontSize = 13.sp,
                    fontWeight = FontWeight.Bold,
                    maxLines = 1,
                )
                if (desc.isNotEmpty()) {
                    Text(
                        desc, color = WsDim, fontSize = 11.sp,
                        maxLines = 2, overflow = TextOverflow.Ellipsis,
                    )
                }
            }
        }
    }
}

/**
 * 真结构预览（与 iOS WorkshopTowerPreview 同口径）：按导出
 * layoutPositions 同一算法复算每个命令方块的真实坐标，
 * 左侧视（x-y 投影，越靠前越亮）+ 右俯视（x-z 投影，
 * 越高越亮）方块点阵。首块命令方块橙、连锁青、按钮红，
 * 尺寸标注在两图题行与图例行；螺旋俯视是周边环、紧凑
 * 是满铺面，一眼分清。不再画等距层板金字塔。
 */
@Composable
internal fun WsTowerPreview(
    estimate: Estimate?,
    side: Int,
    layout: LayoutKind,
    layerEnabled: Boolean,
    density: List<Float> = emptyList(),
) {
    // MC 方块本色（莫奈式降饱和）：命令橙 / 连锁青 / 按钮红
    val commandColor = Color(0xFFE08C29)
    val chainColor = Color(0xFF299E80)
    val buttonColor = Color(0xFFD9454D)
    val sizeX = maxOf(2, estimate?.sizeX ?: side)
    val sizeY = maxOf(0, estimate?.sizeY ?: 0)
    val sizeZ = maxOf(
        2,
        estimate?.sizeZ
            ?: (side + if (layout == LayoutKind.DENSE) 1 else 0),
    )
    val blocks = maxOf(0, estimate?.blocks ?: 0)

    // 真实坐标（与 MusicExporter.layoutPositions 同算法）+
    // 两投影分箱（每轴最多 56 箱，命令/按钮标记不被抽稀）
    val projections = remember(estimate, layout, side) {
        val positions = mutableListOf<Triple<Int, Int, Int>>()
        // 主线程预览只采样至多约 6000 点分箱（最终每轴 ≤56 箱），
        // 不为十万块建等长坐标表
        val sampleStep = maxOf(1, (blocks + 5999) / 6000)
        var blockIndex = 0
        fun addSampled(x: Int, y: Int, z: Int) {
            // 首/末块恒采样：末块决定塔顶层，漏采会让侧视
            // 预览高度比估算 sizeY 矮一层（与导出不一致）
            if (blockIndex % sampleStep == 0 || blockIndex == 0 ||
                blockIndex == blocks - 1
            ) {
                positions += Triple(x, y, z)
            }
            blockIndex++
        }
        if (blocks > 0) {
            val s = sizeX
            if (layout == LayoutKind.DENSE) {
                var y = 0
                while (blockIndex < blocks) {
                    val zOrder = if (y % 2 == 0) {
                        (0 until s).toList()
                    } else {
                        (0 until s).reversed()
                    }
                    for ((rowIdx, z) in zOrder.withIndex()) {
                        val xOrder = if (rowIdx % 2 == 0) {
                            (0 until s).toList()
                        } else {
                            (0 until s).reversed()
                        }
                        for (x in xOrder) {
                            if (blockIndex < blocks) {
                                addSampled(x, y, z + 1)
                            }
                        }
                    }
                    y++
                }
            } else {
                var x = 0
                var y = 0
                var z = s - 1
                addSampled(x, y, z)
                val dirs = listOf(1 to 0, 0 to -1, -1 to 0, 0 to 1)
                var run = 0
                while (blockIndex < blocks) {
                    val (dx, dz) = dirs[run % 4]
                    var step = 0
                    while (step < s - 1 && blockIndex < blocks) {
                        x += dx
                        z += dz
                        addSampled(x, y, z)
                        step++
                    }
                    if (blockIndex >= blocks) break
                    y++
                    addSampled(x, y, z)
                    run++
                }
            }
        }
        val button = if (layout == LayoutKind.DENSE) {
            Triple(0, 0, 0)
        } else {
            Triple(0, 1, sizeX - 1)
        }
        // 每格: [亮度, 命令标记, 按钮标记]
        fun project(sideView: Boolean):
            Triple<Map<Int, FloatArray>, Int, Int> {
            val dimCols = sizeX
            val dimRows = if (sideView) maxOf(1, sizeY) else sizeZ
            val cols = minOf(dimCols, 56)
            val rows = minOf(dimRows, 56)
            val map = mutableMapOf<Int, FloatArray>()
            fun put(
                col: Int, row: Int, intensity: Float,
                command: Boolean, isButton: Boolean,
            ) {
                val bc = minOf(cols - 1, col * cols / maxOf(1, dimCols))
                val br = minOf(rows - 1, row * rows / maxOf(1, dimRows))
                val cell = map.getOrPut(br * 1000 + bc) {
                    floatArrayOf(0f, 0f, 0f)
                }
                if (intensity > cell[0]) cell[0] = intensity
                if (command) cell[1] = 1f
                if (isButton) cell[2] = 1f
            }
            for ((index, pos) in positions.withIndex()) {
                if (sideView) {
                    put(
                        pos.first, pos.second,
                        (pos.third + 1).toFloat() / sizeZ,
                        index == 0, false,
                    )
                } else {
                    put(
                        pos.first, pos.third,
                        if (sizeY > 0) {
                            (pos.second + 1).toFloat() / sizeY
                        } else {
                            1f
                        },
                        index == 0, false,
                    )
                }
            }
            if (blocks > 0) {
                if (sideView) {
                    put(button.first, button.second, 1f, false, true)
                } else {
                    put(button.first, button.third, 1f, false, true)
                }
            }
            return Triple(map, cols, rows)
        }
        project(true) to project(false)
    }

    @Composable
    fun Projection(
        title: String,
        dim: String,
        data: Triple<Map<Int, FloatArray>, Int, Int>,
        sideView: Boolean,
        modifier: Modifier = Modifier,
    ) {
        Column(modifier) {
            Row(
                Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    title, color = WsText, fontSize = 11.sp,
                    fontWeight = FontWeight.SemiBold,
                )
                Text(
                    dim, color = WsDim, fontSize = 10.sp,
                    maxLines = 1, overflow = TextOverflow.Ellipsis,
                )
            }
            Spacer(Modifier.height(4.dp))
            Box(
                Modifier.fillMaxWidth().height(138.dp)
                    .clip(RoundedCornerShape(14.dp))
                    .background(Win.GlassFill)
                    .border(1.dp, Win.Border, RoundedCornerShape(14.dp)),
            ) {
                Canvas(Modifier.fillMaxSize()) {
                    val (cells, cols, rows) = data
                    val pad = 10f
                    val availW = maxOf(10f, size.width - pad * 2)
                    val availH = maxOf(10f, size.height - pad * 2)
                    // 方块等比：格边长取两轴较小者，居中
                    val cellSide = minOf(availW / cols, availH / rows)
                    val gridW = cellSide * cols
                    val gridH = cellSide * rows
                    val originX = (size.width - gridW) / 2f
                    val originY = (size.height - gridH) / 2f
                    drawRect(
                        color = Win.TextDim.copy(alpha = 0.55f),
                        topLeft = Offset(originX, originY),
                        size = androidx.compose.ui.geometry.Size(
                            gridW, gridH,
                        ),
                        style = Stroke(1f),
                    )
                    val gap = if (cellSide >= 6f) 1f else 0.5f
                    for ((key, cell) in cells) {
                        val bc = key % 1000
                        val br = key / 1000
                        // 侧视 y 向上、俯视 z 向下（北在上）
                        val drawRow = if (sideView) rows - 1 - br else br
                        val left = originX + bc * cellSide + gap / 2f
                        val top = originY + drawRow * cellSide + gap / 2f
                        val w = maxOf(1f, cellSide - gap)
                        if (cell[1] > 0f) {
                            drawRect(
                                commandColor, Offset(left, top),
                                androidx.compose.ui.geometry.Size(w, w),
                            )
                        } else if (cell[0] > 0f) {
                            drawRect(
                                chainColor.copy(
                                    alpha = 0.30f + 0.70f * cell[0],
                                ),
                                Offset(left, top),
                                androidx.compose.ui.geometry.Size(w, w),
                            )
                        }
                        if (cell[2] > 0f) {
                            val center = Offset(
                                left + w / 2f, top + w / 2f,
                            )
                            val r = maxOf(2.5f, cellSide * 0.34f)
                            drawCircle(buttonColor, r, center)
                            drawCircle(
                                Color.White.copy(alpha = 0.85f), r,
                                center, style = Stroke(1f),
                            )
                        }
                    }
                }
                if (estimate == null) {
                    Text(
                        "待解析", color = WsDim, fontSize = 11.sp,
                        modifier = Modifier.align(Alignment.Center),
                    )
                }
            }
        }
    }

    Row(
        Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Projection(
            title = "侧视",
            dim = if (estimate == null) {
                "宽 $sizeX 格"
            } else {
                "宽 $sizeX × 高 $sizeY 格"
            },
            data = projections.first,
            sideView = true,
            modifier = Modifier.weight(1f),
        )
        Projection(
            title = "俯视",
            dim = "$sizeX × $sizeZ 格",
            data = projections.second,
            sideView = false,
            modifier = Modifier.weight(1f),
        )
    }
    Spacer(Modifier.height(8.dp))
    Row(
        Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        for ((color, label) in listOf(
            commandColor to "命令方块",
            chainColor to "连锁",
            buttonColor to "按钮",
        )) {
            Row(
                horizontalArrangement = Arrangement.spacedBy(4.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Box(
                    Modifier.size(9.dp)
                        .clip(RoundedCornerShape(2.dp))
                        .background(color),
                )
                Text(label, color = WsDim, fontSize = 11.sp)
            }
        }
        Spacer(Modifier.weight(1f))
        Text(
            if (estimate == null) {
                "选曲解析后显示"
            } else {
                "${sizeX}×${sizeY}×${sizeZ} 格 · $blocks 块" +
                    if (layerEnabled) " · 叠加开" else ""
            },
            color = WsDim, fontSize = 11.sp, maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
    if (density.isNotEmpty()) {
        Spacer(Modifier.height(8.dp))
        Text("音符分布（全曲）", color = WsDim, fontSize = 11.sp)
        Spacer(Modifier.height(4.dp))
        Canvas(
            Modifier.fillMaxWidth().height(36.dp)
                .clip(RoundedCornerShape(10.dp))
                .background(WsPanelHigh),
        ) {
            val barW = size.width / density.size
            density.forEachIndexed { i, v ->
                val h = maxOf(2f, size.height * v)
                drawRect(
                    color = Win.Accent.copy(alpha = 0.35f + 0.65f * v),
                    topLeft = Offset(i * barW + 1f, size.height - h),
                    size = androidx.compose.ui.geometry.Size(
                        maxOf(1f, barW - 2f), h,
                    ),
                )
            }
        }
    }
    Spacer(Modifier.height(8.dp))
    Row(
        Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.SpaceBetween,
    ) {
        Text(
            "塔高 ${estimate?.sizeY ?: 0} 层",
            color = WsText, fontSize = 12.sp,
            fontWeight = FontWeight.Bold,
        )
        Text(
            "占地 ${sizeX}×${sizeZ}",
            color = WsDim, fontSize = 12.sp,
        )
        Text(
            "命令 ${estimate?.events ?: 0}",
            color = WsDim, fontSize = 12.sp,
        )
        Text(
            (if (layout == LayoutKind.SPIRAL) "螺旋" else "紧凑") +
                if (layerEnabled) " · 叠加开" else " · 叠加关",
            color = if (layerEnabled) WsText else WsDim,
            fontSize = 12.sp,
        )
    }
}
