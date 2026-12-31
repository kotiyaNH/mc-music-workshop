package ci.kz.kotiya.midiplayer.ui2

import android.content.Context
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.gestures.scrollBy
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.changedToDown
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChange
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ci.kz.kotiya.midiplayer.GmNames
import ci.kz.kotiya.midiplayer.ParsedMidi
import ci.kz.kotiya.midiplayer.ScoreRenderer
import ci.kz.kotiya.midiplayer.Ui2AccentStore
import ci.kz.kotiya.midiplayer.Win
import ci.kz.kotiya.midiplayer.core2.CoreChannelInfo
import ci.kz.kotiya.midiplayer.core2.CoreLibrary
import ci.kz.kotiya.midiplayer.core2.CoreParsed
import ci.kz.kotiya.midiplayer.core2.CorePlayer
import ci.kz.kotiya.midiplayer.core2.CorePlayerState
import ci.kz.kotiya.midiplayer.core2.coreFormatTime
import ci.kz.kotiya.midiplayer.ui2.shell.LocalPhoneForm
import ci.kz.kotiya.midiplayer.ui2.shell.LocalWin2Manager
import ci.kz.kotiya.midiplayer.ui2.shell.rememberWindowScrollState
import ci.kz.kotiya.midiplayer.ui2.shell.Win2Kind
import java.io.File
import kotlin.math.roundToInt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import ui.feice.mochi.basic.MochiButton
import ui.feice.mochi.shape.MochiRoundedRectangle
import ui.feice.mochi.basic.MochiButtonDefaults
import ui.feice.mochi.basic.MochiButtonStyle
import ui.feice.mochi.basic.MochiEmptyState
import ui.feice.mochi.basic.MochiSurface
import ui.feice.mochi.basic.MochiWavyProgressBar
import ui.feice.mochi.basic.MochiIconButton

/**
 * UI2 面板（安卓 DAW 改造）：音轨 / 钢琴卷帘 / 混音统一电脑 DAW 样式——
 * 左侧固定轨道头（名称/M/S/音量/声像/试听，直连 CorePlayer），
 * 右侧横向时间轴（音符块按通道行绘制 + 密度波形底纹），顶部标尺
 * （小节/拍刻度，按曲目 beatTimes/拍号推导，无拍点时按 BPM 推导），
 * 播放头贯通标尺与轨道区全高随 position 移动；横向缩放（工具栏按钮 +
 * 双指捏合）与横向滚动（原生滚动/惯性）真接线，点按时间轴/拖动标尺跳转。
 * 平板横屏密度：轨道头随窗宽分档（≤窗宽 46%）、行高随窗高/通道数分档。五线谱保持可读可导出。
 * 无曲空态单行 + 去曲库。窗内一层玻璃：面板实色，模糊只在窗口层。
 */

private val Ui2TrackColorsDark = listOf(
    Color(0xFF38BDF8), Color(0xFFF472B6), Color(0xFF34D399),
    Color(0xFFFBBF24), Color(0xFFA78BFA), Color(0xFFFB7185),
    Color(0xFF22D3EE), Color(0xFFA3E635), Color(0xFFF97316),
    Color(0xFF94A3B8), Color(0xFF60A5FA), Color(0xFFE879F9),
    Color(0xFF2DD4BF), Color(0xFFFACC15), Color(0xFF818CF8),
    Color(0xFFF87171),
)

/** 轨道色：亮色盘为深底优化，浅色泳道白底上 1.4-2.3:1
 * 音符化掉；浅色同色相压暗 0.52 倍保 ≥3:1。 */
private fun ui2TrackColor(channel: Int): Color {
    val c = Ui2TrackColorsDark[channel % 16]
    return if (Win.isDark) c else Color(
        red = c.red * 0.52f, green = c.green * 0.52f,
        blue = c.blue * 0.52f, alpha = c.alpha,
    )
}

private fun ui2InstrumentName(ch: CoreChannelInfo): String =
    if (ch.isDrums) "鼓组" else GmNames.nameForProgram(ch.program)

/** 无 library 参数时的显示名：去哈希前缀，纯哈希名不裸露。 */
private fun ui2TrackDisplayTitle(title: String): String =
    CoreLibrary.stripHashPrefix(title) ?: "未命名曲目"

/** 无曲空态：MochiEmptyState + 去曲库（不堆卡片、不放死按钮）。
 *  长降级文案进 message，短标题进 title，不截断原因。 */
@Composable
internal fun Ui2EmptyPanel(
    title: String,
    onGoLibrary: () -> Unit,
) {
    Box(
        Modifier.fillMaxSize().padding(24.dp),
        contentAlignment = Alignment.Center,
    ) {
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            modifier = Modifier
                .background(Ui2.CardFillSoft, Ui2.InnerRadius)
                .padding(16.dp),
        ) {
            MochiEmptyState(
                title = if (title.length > 12) "暂时打不开" else title,
                message = if (title.length > 12) title else null,
                modifier = Modifier.semantics {
                    liveRegion = LiveRegionMode.Polite
                    contentDescription = title
                },
            )
            Spacer(Modifier.height(16.dp))
            Ui2PrimaryButton("去曲库选一首") { onGoLibrary() }
        }
    }
}

@Composable
private fun rememberUi2State(): CorePlayerState {
    val state by CorePlayer.state.collectAsState()
    return state
}

/**
 * 播放位置（延迟读）：逐帧值只写 State，不在组合期读取——
 * Canvas 在绘制阶段读 [State.value] 只失效绘制、不重组整屏；
 * 暂停时跟随 positionFlow，seek 后播放头立即到位。
 * 组合期需要位置（标题时间/BPM/小节）用 [rememberUi2Position]
 * 的 0.25 秒量化值，整屏重组从逐帧降到每秒至多 4 次。
 */
@Composable
private fun rememberUi2PositionState(playing: Boolean): State<Double> {
    val flowPos by CorePlayer.positionFlow.collectAsState()
    val framePos = remember {
        mutableDoubleStateOf(CorePlayer.positionNow())
    }
    LaunchedEffect(playing) {
        framePos.doubleValue = CorePlayer.positionNow()
        // 封顶约 30fps：旧版全刷新率（90/120Hz）逐帧
        // 写位置、整幅 DAW Canvas（轨道+音符块）逐帧
        // 重绘，播放即持续发热；播放头 30fps 足够顺
        // （iOS 位置发布 15Hz、电平 15fps 同口径降帧）。
        var lastNs = 0L
        while (playing) {
            withFrameNanos { frameNs ->
                if (frameNs - lastNs >= 33_000_000L) {
                    lastNs = frameNs
                    framePos.doubleValue =
                        CorePlayer.positionNow()
                }
            }
        }
    }
    val pausedPos = rememberUpdatedState(flowPos)
    return if (playing) framePos else pausedPos
}

/** 组合期量化位置：0.25 秒一档，供文本/BPM/小节显示。 */
@Composable
private fun rememberUi2Position(positionState: State<Double>): Double {
    val quantized by remember(positionState) {
        derivedStateOf { (positionState.value * 4).toInt() / 4.0 }
    }
    return quantized
}

// ---------------- DAW 小控件 ----------------

/**
 * 工具栏小按钮（高 44dp 最小热区）：Mochi 实色胶囊换芯，
 * 选中走 MochiDefaults 同源、主操作（accent）保黑白反色，
 * 按压放大/指尖高光/触感由库给。
 * 不加防连点守卫：缩放/移调/速度需连点，语义与旧版一致。
 */
@Composable
private fun Ui2ToolButton(
    text: String,
    selected: Boolean = false,
    accent: Boolean = false,
    enabled: Boolean = true,
    height: androidx.compose.ui.unit.Dp = 44.dp,
    onClick: () -> Unit,
) {
    val emphasized = selected || accent
    // Tool 液态玻璃：主操作 ProminentGlass、选中/普通
    // Glass；选中纯黑改强调 tint 玻璃
    val style = if (accent) {
        MochiButtonStyle.ProminentGlass
    } else {
        MochiButtonStyle.Glass
    }
    val container = when {
        accent -> Win.Accent.copy(alpha = 0.88f)
        selected -> Win.Accent.copy(alpha = 0.32f)
        else -> Win.GlassFill
    }
    val emphasizedContent = when {
        accent -> Win.OnAccent
        else -> Win.TextMain
    }
    MochiButton(
        onClick = onClick,
        modifier = Modifier.height(height)
            .widthIn(min = height)
            .semantics(mergeDescendants = true) {
                contentDescription = text
                stateDescription = when {
                    !enabled -> "已禁用"
                    selected -> "已选中"
                    else -> "未选中"
                }
            },
        enabled = enabled,
        style = style,
        colors = MochiButtonDefaults.colors(style).copy(
            container = container,
            content = if (emphasized) emphasizedContent else Win.TextMain,
            outline = Win.GlassHighlight,
            disabledContainer = Win.GlassFill.copy(alpha = 0.55f),
            disabledContent = Win.TextDisabled,
        ),
        contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp),
        minHeight = height,
    ) {
        // 播放/暂停、全屏/还原等状态文案交叉淡入，不硬切
        val motion = ui2MotionEnabled()
        AnimatedContent(
            targetState = text,
            transitionSpec = {
                if (motion) {
                    fadeIn(tween(160)) togetherWith
                        fadeOut(tween(120))
                } else {
                    EnterTransition.None togetherWith
                        ExitTransition.None
                }
            },
            label = "toolButtonText",
        ) { label ->
        Text(
            label,
            color = when {
                !enabled -> Win.TextDisabled
                emphasized -> emphasizedContent
                else -> Win.TextMain
            },
            fontSize = 12.sp,
            fontWeight = if (emphasized) {
                FontWeight.Bold
            } else {
                FontWeight.Medium
            },
            maxLines = 1,
        )
        }
    }
}

/**
 * 轨道头 M/S 圆钮（48dp 满热区）：MochiIconButton 换芯，
 * M 选中红、S 选中黄（DAW 惯例）不变，未选实色底。
 * 行高已按内容对齐（宽 134 / 窄 156，见 DawFrame），
 * 48 不再挤滑杆行。
 */
@Composable
private fun Ui2MsButton(
    text: String,
    selected: Boolean,
    selectedBg: Color,
    selectedFg: Color,
    onClick: () -> Unit,
) {
    // M/S 玻璃：选中语义色 tint 玻璃、未选玻璃填充
    val style = MochiButtonStyle.Glass
    MochiIconButton(
        onClick = onClick,
        modifier = Modifier.semantics(mergeDescendants = true) {
            contentDescription = if (text == "M") "静音" else "独奏"
            stateDescription = if (selected) "已开启" else "未开启"
        },
        style = style,
        colors = MochiButtonDefaults.colors(style).copy(
            container = if (selected) {
                selectedBg.copy(alpha = 0.38f)
            } else {
                Win.GlassFill
            },
            content = Win.TextMain,
            outline = Win.GlassHighlight,
        ),
        size = 48.dp,
    ) {
        Text(
            text,
            color = Win.TextMain,
            fontSize = 11.sp, fontWeight = FontWeight.Bold, maxLines = 1,
        )
    }
}

/**
 * 轨道头迷你推子（音量/声像/主音量）：自研 Ui2Slider
 * 绝对定位即时跟随（MochiSlider 相对拖动是跟手差的
 * 根因之一），行高 36、轨道 8dp 加宽、小 slop 轴锁。
 * 拖动本地态即时显示数值；回调父级（CorePlayer 状态/
 * 落盘）40ms 节流、松手必发终值，不逐帧重组 DAW。
 * 声像双极 origin=0 + 正中吸附。
 */
@Composable
private fun Ui2MiniSlider(
    label: String,
    valueText: String,
    value: Float,
    range: ClosedFloatingPointRange<Float>,
    accent: Color,
    labelWidth: androidx.compose.ui.unit.Dp = 28.dp,
    sliderHeight: androidx.compose.ui.unit.Dp = 36.dp,
    formatValue: ((Float) -> String)? = null,
    onValueChange: (Float) -> Unit,
) {
    val bipolar = range.start < 0f && range.endInclusive > 0f
    var local by remember { mutableStateOf<Float?>(null) }
    var lastSentMs by remember { mutableStateOf(0L) }
    var pending by remember { mutableStateOf<Float?>(null) }
    val displayText = local?.let { formatValue?.invoke(it) }
        ?: valueText
    Row(
        Modifier.fillMaxWidth().height(sliderHeight),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            label, color = Win.TextDim, fontSize = 11.sp, maxLines = 1,
            modifier = Modifier.width(labelWidth),
        )
        Ui2Slider(
            value = (local ?: value)
                .coerceIn(range.start, range.endInclusive),
            onValueChange = { v ->
                local = v
                val now = android.os.SystemClock.elapsedRealtime()
                if (now - lastSentMs >= 40L) {
                    lastSentMs = now
                    pending = null
                    onValueChange(v)
                } else {
                    pending = v
                }
            },
            onValueChangeFinished = {
                pending?.let { onValueChange(it) }
                pending = null
                lastSentMs = 0L
                local = null
            },
            modifier = Modifier.weight(1f)
                .semantics {
                    contentDescription = "$label，当前 $displayText"
                },
            valueRange = range,
            origin = if (bipolar) 0f else null,
            detents = if (bipolar) listOf(0f) else emptyList(),
            activeTrack = accent,
            inactiveTrack = Win.TextDim.copy(alpha = 0.45f),
            trackHeight = 8.dp,
            height = sliderHeight,
        )
        Text(
            displayText, color = Win.TextDim, fontSize = 11.sp,
            maxLines = 1,
            textAlign = TextAlign.End,
            modifier = Modifier.width(38.dp),
        )
    }
}

/** 声像数值文案：L50 / C / R50。 */
private fun ui2PanText(pan: Float): String = when {
    pan < -0.02f -> "L${(-pan * 100).roundToInt()}"
    pan > 0.02f -> "R${(pan * 100).roundToInt()}"
    else -> "C"
}

// ---------------- 轨道头 ----------------

/**
 * 左侧固定轨道头：名称 / M / S / 试听 / 音量 / 声像，全部直连 CorePlayer。
 * 宽头（≥208dp）三行紧凑排布；窄头（手机）控件另起一行保名称可读。
 */
@Composable
private fun Ui2TrackHeader(
    ch: CoreChannelInfo,
    rowIndex: Int,
    rowHeight: androidx.compose.ui.unit.Dp,
    wide: Boolean,
    muted: Boolean,
    solo: Boolean,
    active: Boolean,
    volume: Float,
    pan: Float,
    onPreview: () -> Unit,
) {
    val color = ui2TrackColor(ch.channel % 16)
    val gridLine = Win.GridLine
    Column(
        Modifier.fillMaxWidth().height(rowHeight)
            .background(if (rowIndex % 2 == 0) Ui2.CardFill else Ui2.CardFillSoft)
            .drawBehind {
                drawLine(
                    gridLine, Offset(0f, size.height - 0.5f),
                    Offset(size.width, size.height - 0.5f), strokeWidth = 1f,
                )
                drawLine(
                    gridLine, Offset(size.width - 0.5f, 0f),
                    Offset(size.width - 0.5f, size.height), strokeWidth = 1f,
                )
            }
            .padding(horizontal = 8.dp, vertical = 4.dp),
        verticalArrangement = Arrangement.Center,
    ) {
        val msButtons: @Composable () -> Unit = {
            Ui2MsButton("M", muted, Color(0xFFC93A3F), Color.White) {
                CorePlayer.setChannelMuted(ch.channel, !muted)
            }
            Spacer(Modifier.width(4.dp))
            Ui2MsButton("S", solo, Color(0xFFF5C518), Color(0xFF1A1A1A)) {
                CorePlayer.setSolo(ch.channel, !solo)
            }
            Spacer(Modifier.width(4.dp))
            // 试听与 M/S 同行高 48dp 满热区
            Ui2ToolButton("试听", height = 48.dp) { onPreview() }
        }
        Row(verticalAlignment = Alignment.CenterVertically) {
            Box(
                Modifier.size(10.dp).clip(Ui2CapsuleShape)
                    .background(color.copy(alpha = if (active) 1f else 0.35f)),
            )
            Spacer(Modifier.width(8.dp))
            Text(
                "通道 ${ch.channel + 1} · ${ui2InstrumentName(ch)}",
                color = if (muted) Win.TextDim else Win.TextMain,
                fontSize = 13.sp,
                fontWeight = if (active) FontWeight.Bold else FontWeight.SemiBold,
                maxLines = 1, overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )
            if (wide) msButtons()
        }
        if (!wide) {
            Spacer(Modifier.height(3.dp))
            Row(verticalAlignment = Alignment.CenterVertically) {
                msButtons()
                Spacer(Modifier.width(8.dp))
                Text(
                    "${ch.noteCount} 音符", color = Win.TextDim,
                    fontSize = 11.sp, maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
            }
        }
        Spacer(Modifier.height(2.dp))
        Ui2MiniSlider(
            "音量", "${(volume * 100).roundToInt()}%", volume, 0f..1f, color,
            formatValue = { "${(it * 100).roundToInt()}%" },
        ) { CorePlayer.setChannelVolume(ch.channel, it) }
        Ui2MiniSlider(
            "声像", ui2PanText(pan), pan, -1f..1f, color,
            formatValue = { ui2PanText(it) },
        ) { CorePlayer.setChannelPan(ch.channel, it) }
    }
}

// ---------------- 拍格模型 ----------------

/**
 * 标尺/网格拍格：优先曲目 beatTimes（每四分音符拍时间点）
 * + 拍号 beatsPerBar/beatUnit；SMPTE/无拍点时按 BPM
 * （bpmAt(0)，无速度段默认 120）与时长推导。
 *
 * 小节长按 beatUnit 折算：每小节四分音符数 =
 * beatsPerBar*4/beatUnit（6/8 = 3、3/8 = 1.5、3/2 = 6），
 * 非 /4 拍号小节线落在四分拍之间时按时间插值定位，
 * 不把分子当四分拍数硬算。
 */
private class Ui2BeatGrid(
    val beatTimes: List<Double>,
    val beatsPerBar: Int,
    val beatUnit: Int,
    val derived: Boolean,
) {
    /** 每小节折合四分音符拍数（可为小数）。 */
    val quartersPerBar: Double =
        beatsPerBar * 4.0 / beatUnit.coerceAtLeast(1)

    /** 四分拍位置（可小数）对应时间，段内线性插值。 */
    fun timeAtQuarter(pos: Double): Double {
        if (beatTimes.isEmpty()) return 0.0
        if (pos <= 0.0) return beatTimes.first()
        val idx = pos.toInt()
        if (idx >= beatTimes.lastIndex) {
            // 末拍之后按末段时长外推
            val last = beatTimes.last()
            if (beatTimes.size < 2) return last
            val seg = beatTimes.last() - beatTimes[beatTimes.lastIndex - 1]
            return last + (pos - beatTimes.lastIndex) * seg
        }
        val frac = pos - idx
        return beatTimes[idx] +
            (beatTimes[idx + 1] - beatTimes[idx]) * frac
    }

    /** 首小节时长（估算横向密度决定刻度抽稀）。 */
    fun firstBarSeconds(fallbackBpm: Double): Double {
        if (beatTimes.size >= 2) {
            val d = timeAtQuarter(quartersPerBar) - beatTimes[0]
            if (d > 0.01) return d
        }
        val bpm = if (fallbackBpm > 1.0) fallbackBpm else 120.0
        return 60.0 / bpm * quartersPerBar
    }

    /** [time] 处四分拍序号（0 起，二分定位）。 */
    fun beatIndexAt(time: Double): Int {
        if (beatTimes.isEmpty()) return 0
        val idx = beatTimes.binarySearch(time)
        return if (idx >= 0) idx else (-idx - 2).coerceAtLeast(0)
    }

    /** [time] 处 (小节号, 小节内拍号) 均 1 起，拍号按 beatUnit 计。 */
    fun barBeatAt(time: Double): Pair<Int, Int> {
        if (beatTimes.isEmpty() || quartersPerBar <= 0.0) return 1 to 1
        val idx = beatIndexAt(time)
        val segStart = beatTimes[idx]
        val segEnd = beatTimes.getOrNull(idx + 1)
        val frac = if (segEnd != null && segEnd > segStart) {
            ((time - segStart) / (segEnd - segStart))
                .coerceIn(0.0, 1.0)
        } else {
            0.0
        }
        val quarterPos = idx + frac
        val bar = (quarterPos / quartersPerBar).toInt()
        val unitPos = (quarterPos - bar * quartersPerBar) *
            beatUnit / 4.0
        return (bar + 1) to (unitPos.toInt() + 1)
            .coerceIn(1, beatsPerBar)
    }

    /** 第 [bar] 小节（0 起）起始时间。 */
    fun barStartTime(bar: Int): Double =
        timeAtQuarter(bar * quartersPerBar)
}

private fun ui2BeatGridOf(parsed: CoreParsed): Ui2BeatGrid {
    val beatsPerBar = parsed.beatsPerBar.coerceIn(1, 32)
    val beatUnit = parsed.beatUnit
        .takeIf { it in setOf(1, 2, 4, 8, 16, 32, 64) } ?: 4
    if (parsed.beatTimes.size >= 2) {
        return Ui2BeatGrid(
            parsed.beatTimes, beatsPerBar, beatUnit,
            derived = false,
        )
    }
    val bpm = parsed.bpmAt(0.0).let { if (it > 1.0) it else 120.0 }
    val beatDur = 60.0 / bpm
    val count = (parsed.duration / beatDur).toInt().coerceIn(0, 200_000)
    val times = ArrayList<Double>(count + 1)
    for (i in 0..count) times.add(i * beatDur)
    return Ui2BeatGrid(times, beatsPerBar, beatUnit, derived = true)
}

private enum class Ui2DawKind { TRACKS, MIXER, ROLL }

// ---------------- DAW 主面板（音轨/混音/卷帘统一） ----------------

@Composable
private fun Ui2DawPanel(kind: Ui2DawKind, onGoLibrary: () -> Unit) {
    val state = rememberUi2State()
    val parsed = state.parsed
    if (parsed == null || state.currentTrack == null) {
        Ui2EmptyPanel("未打开曲目", onGoLibrary)
        return
    }
    val scope = rememberCoroutineScope()
    val densityPx = LocalDensity.current.density
    val positionState = rememberUi2PositionState(state.isPlaying)
    val position = rememberUi2Position(positionState)
    val duration = parsed.duration.coerceAtLeast(0.001)
    val beatGrid = remember(parsed) { ui2BeatGridOf(parsed) }
    val channelRow = remember(parsed) {
        parsed.channels.mapIndexed { i, ch -> ch.channel to i }.toMap()
    }
    // 每通道密度桶（力度加权，全曲归一）：时间轴波形感底纹，按曲缓存
    val densityBuckets = remember(parsed) {
        val bucketCount = 512
        val raw = parsed.channels.associate { ch ->
            ch.channel to FloatArray(bucketCount)
        }
        var globalMax = 1f
        for (n in parsed.notes) {
            val b = raw[n.channel] ?: continue
            val i = ((n.start / duration) * bucketCount).toInt()
                .coerceIn(0, bucketCount - 1)
            b[i] += 0.4f + n.velocity / 127f
            if (b[i] > globalMax) globalMax = b[i]
        }
        raw.mapValues { (_, b) -> FloatArray(b.size) { b[it] / globalMax } }
    }
    // 活跃通道（四分之一秒粒度，activeAt 二分定位，不逐帧全表扫）
    val activeChannels = remember(parsed, (position * 4).toInt()) {
        parsed.activeAt(position).map { it.channel }.toSet()
    }

    val hScroll = remember(parsed) {
        androidx.compose.foundation.ScrollState(0)
    }
    val vScroll = remember(parsed) {
        androidx.compose.foundation.ScrollState(0)
    }
    var follow by remember(parsed) { mutableStateOf(true) }
    // 横向缩放：dp/秒，0 = 自动（短曲全曲适配，长曲 16dp/s 起步滚动）
    var pxPerSec by remember(parsed) { mutableFloatStateOf(0f) }
    var viewportW by remember { mutableIntStateOf(0) }
    var programmaticTarget by remember(parsed) {
        mutableIntStateOf(Int.MIN_VALUE)
    }
    val viewportDp = if (viewportW > 0) viewportW / densityPx else 0f
    val fitPx = if (viewportDp > 0f) {
        (viewportDp / duration).toFloat()
    } else {
        16f
    }
    val defaultPx = if (fitPx >= 8f) fitPx.coerceAtMost(32f) else 16f
    val minPx = minOf(fitPx, 16f).coerceAtLeast(0.05f)
    val maxPx = maxOf(240f, minPx * 4f)
    // 旋转/窗口尺寸变化后钳制，避免缩放越界
    val effectivePx = (if (pxPerSec > 0f) pxPerSec else defaultPx)
        .coerceIn(minPx, maxPx)

    fun setZoom(
        newPx: Float,
        anchorTime: Double,
        anchorViewportX: Float,
        immediate: Boolean = false,
    ) {
        val clamped = newPx.coerceIn(minPx, maxPx)
        pxPerSec = clamped
        val target = (anchorTime * clamped * densityPx - anchorViewportX)
            .roundToInt().coerceAtLeast(0)
        scope.launch {
            if (!immediate) withFrameNanos { }
            programmaticTarget = target
            hScroll.scrollTo(target)
        }
    }

    fun zoomBy(factor: Float) {
        // 点击时刻读逐帧真值，不用组合期量化值
        val posNow = positionState.value
        val playheadX = (posNow * effectivePx * densityPx).toFloat() -
            hScroll.value
        if (viewportW > 0 && playheadX in 0f..viewportW.toFloat()) {
            setZoom(effectivePx * factor, posNow, playheadX)
        } else {
            val centerX = viewportW / 2f
            val centerTime = (hScroll.value + centerX) /
                (effectivePx * densityPx)
            setZoom(effectivePx * factor, centerTime.toDouble(), centerX)
        }
    }

    // 双指捏合：以指尖中心时间为锚缩放 + 双指平移滚动
    val currentPinch by rememberUpdatedState {
        ratio: Float, centroidX: Float, panX: Float, panY: Float ->
        if (ratio != 1f) {
            val anchorTime = (hScroll.value + centroidX) /
                (effectivePx * densityPx)
            setZoom(
                effectivePx * ratio, anchorTime.toDouble(), centroidX,
                immediate = true,
            )
        }
        if (panX != 0f || panY != 0f) {
            scope.launch {
                if (panX != 0f) hScroll.scrollBy(-panX)
                if (panY != 0f) vScroll.scrollBy(-panY)
            }
        }
    }
    // 点按时间轴/标尺跳转（x 为视口坐标）
    val currentSeekAt by rememberUpdatedState { viewportX: Float ->
        val t = (hScroll.value + viewportX) / (effectivePx * densityPx)
        CorePlayer.seekTo(t.toDouble().coerceIn(0.0, duration))
    }

    // 跟随播放头：越出视口右缘/左缘时翻页（播放头落到视口 28% 处）
    // position 逐帧变化：用 snapshotFlow 收集，不以 position
    // 为 LaunchedEffect key 逐帧取消+重启协程
    val playingNowState by rememberUpdatedState(state.isPlaying)
    LaunchedEffect(follow, effectivePx, viewportW, positionState) {
        if (!follow || viewportW <= 0) return@LaunchedEffect
        snapshotFlow { positionState.value }.collect { pos ->
            if (!playingNowState) return@collect
            val px = (pos * effectivePx * densityPx).roundToInt()
            if (px < hScroll.value + 4 ||
                px > hScroll.value + viewportW * 0.92f
            ) {
                val target = (px - viewportW * 0.28f).roundToInt()
                    .coerceAtLeast(0)
                programmaticTarget = target
                hScroll.scrollTo(target)
            }
        }
    }
    // 用户手动横滚即关跟随（程序化翻页/缩放不误关）
    val followNow by rememberUpdatedState(follow)
    LaunchedEffect(hScroll) {
        snapshotFlow { hScroll.value }.collect { v ->
            if (v == programmaticTarget) {
                programmaticTarget = Int.MIN_VALUE
            } else if (followNow && hScroll.isScrollInProgress) {
                follow = false
            }
        }
    }

    val title = when (kind) {
        Ui2DawKind.TRACKS -> "音轨"
        Ui2DawKind.MIXER -> "混音台"
        Ui2DawKind.ROLL -> "钢琴卷帘"
    }
    // 标尺密度按 dp 算（effectivePx 本就是 dp/秒）：旧版乘 densityPx
    // 后拿 px 阈值比，高密度屏刻度/小节号密约 3 倍互相压字。
    val barDp = (beatGrid.firstBarSeconds(parsed.bpmAt(0.0)) *
        effectivePx).toFloat()
    val beatDp = (barDp / beatGrid.quartersPerBar).toFloat()
    val drawBeats = beatDp >= 8f
    val barStep = when {
        barDp >= 28f -> 1
        barDp >= 14f -> 2
        barDp >= 7f -> 4
        else -> 8
    }
    val labelStep = when {
        barDp >= 56f -> 1
        barDp >= 28f -> 2
        barDp >= 14f -> 4
        barDp >= 7f -> 8
        else -> 16
    }
    val bpmNow = parsed.bpmAt(position).roundToInt()
    val (barNow, beatNow) = beatGrid.barBeatAt(position)

    BoxWithConstraints(Modifier.fillMaxSize()) {
        val outerWide = maxWidth >= 820.dp
        // 混音单行要塞主音量+5 速度+移调+清除，820dp 时滑杆被压到
        // 不可拖；960dp 起才单行，中间档走两行版式。
        val mixerWide = maxWidth >= 960.dp
        Column(
            Modifier.fillMaxSize()
                .padding(
                    when {
                        maxWidth >= 1200.dp -> 24.dp
                        outerWide -> 16.dp
                        maxWidth >= 600.dp -> 16.dp
                        else -> 8.dp
                    },
                ),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            // 标题行：面板名 + 播放时间 + 播放/回开头
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(title, color = Win.TextMain, fontSize = 16.sp,
                    fontWeight = FontWeight.Bold, maxLines = 1)
                Spacer(Modifier.width(8.dp))
                Text(
                    "${coreFormatTime(position)} / " +
                        coreFormatTime(state.duration) +
                        " · 小节 $barNow.$beatNow",
                    color = Win.TextDim, fontSize = 12.sp, maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                // 27.8.7 混音全屏入口明示（与 iOS 同步）：
                // 面板内「全屏/还原」钮走窗口最大化同一
                // 路径，内容区 weight 拉满高度；壳外无
                // manager 时不渲染死按钮。
                if (kind == Ui2DawKind.MIXER) {
                    val winManager = LocalWin2Manager.current
                    if (winManager != null) {
                        val maximized = winManager
                            .state(Win2Kind.MIXER).maximized
                        Ui2ToolButton(
                            if (maximized) "还原" else "全屏",
                            selected = maximized,
                        ) {
                            winManager.toggleMaximize(
                                Win2Kind.MIXER,
                            )
                        }
                        Spacer(Modifier.width(8.dp))
                    }
                }
                Ui2ToolButton(
                    if (state.isPlaying) "暂停" else "播放", accent = true,
                ) { CorePlayer.togglePlay() }
                Spacer(Modifier.width(8.dp))
                Ui2ToolButton("回开头") { CorePlayer.seekTo(0.0) }
            }
            // 工具栏：跟随 + 横向缩放（按钮真接线）+ 曲目摘要
            Row(
                Modifier.fillMaxWidth()
                    .scrollEdgeFadeHorizontal(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Ui2ToolButton("跟随播放", selected = follow) {
                    follow = !follow
                }
                Ui2ToolButton("−", enabled = effectivePx > minPx + 0.01f) {
                    zoomBy(1f / 1.4f)
                }
                Text(
                    "${(effectivePx / fitPx * 100).roundToInt()
                        .coerceIn(1, 9999)}%",
                    color = Win.TextDim, fontSize = 12.sp, maxLines = 1,
                    textAlign = TextAlign.Center,
                    modifier = Modifier.width(48.dp),
                )
                Ui2ToolButton("+", enabled = effectivePx < maxPx - 0.01f) {
                    zoomBy(1.4f)
                }
                Ui2ToolButton("全曲") {
                    pxPerSec = fitPx.coerceIn(minPx, maxPx)
                    scope.launch {
                        withFrameNanos { }
                        programmaticTarget = 0
                        hScroll.scrollTo(0)
                    }
                }
                Spacer(Modifier.width(8.dp))
                Text(
                    "${parsed.channels.size} 通道 · ${parsed.notes.size} 音符",
                    color = Win.TextDim, fontSize = 12.sp, maxLines = 1,
                )
            }
            // 混音主控条：主音量 / 速度 / 移调 / 清除 M·S（全真接线）
            if (kind == Ui2DawKind.MIXER) {
                val speedButtons: @Composable () -> Unit = {
                    for (speed in CorePlayer.speeds) {
                        Ui2ToolButton("${speed}×", selected = state.rate == speed) {
                            CorePlayer.setSpeed(speed)
                        }
                        Spacer(Modifier.width(4.dp))
                    }
                }
                val transposeButtons: @Composable () -> Unit = {
                    Text("移调 ${state.transpose}", color = Win.TextMain,
                        fontSize = 12.sp, maxLines = 1)
                    Spacer(Modifier.width(8.dp))
                    Ui2ToolButton("−") {
                        CorePlayer.setTranspose(state.transpose - 1)
                    }
                    Spacer(Modifier.width(4.dp))
                    Ui2ToolButton("+") {
                        CorePlayer.setTranspose(state.transpose + 1)
                    }
                    Spacer(Modifier.width(4.dp))
                    Ui2ToolButton("归零") { CorePlayer.setTranspose(0) }
                }
                val clearButton: @Composable () -> Unit = {
                    Ui2ToolButton(
                        "清除 M/S",
                        enabled = state.mutedChannels.isNotEmpty() ||
                            state.soloChannels.isNotEmpty(),
                    ) { CorePlayer.clearMuteSolo() }
                }
                // 混音主控条：MochiSurface 容器换芯（原自绘
                // clip+background+border），内边距原样。
                MochiSurface(
                    modifier = Modifier.fillMaxWidth(),
                    shape = Ui2InnerShape,
                    color = Ui2.CardFillSoft,
                    contentColor = Win.TextMain,
                ) {
                Box(
                    Modifier.fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 8.dp),
                ) {
                    if (mixerWide) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Box(Modifier.weight(1.2f)) {
                                Ui2MiniSlider(
                                    "主音量",
                                    "${(state.masterVolume * 100).roundToInt()}%",
                                    state.masterVolume, 0f..1f,
                                    Win.Accent, labelWidth = 42.dp,
                                    sliderHeight = 44.dp,
                                    formatValue = {
                                        "${(it * 100).roundToInt()}%"
                                    },
                                ) { CorePlayer.setMasterVolume(it) }
                            }
                            Spacer(Modifier.width(16.dp))
                            speedButtons()
                            Spacer(Modifier.width(8.dp))
                            transposeButtons()
                            Spacer(Modifier.width(8.dp))
                            clearButton()
                        }
                    } else {
                        Column(
                            verticalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Box(Modifier.weight(1f)) {
                                    Ui2MiniSlider(
                                        "主音量",
                                        "${(state.masterVolume * 100)
                                            .roundToInt()}%",
                                        state.masterVolume, 0f..1f,
                                        Win.Accent, labelWidth = 42.dp,
                                        sliderHeight = 44.dp,
                                        formatValue = {
                                            "${(it * 100).roundToInt()}%"
                                        },
                                    ) { CorePlayer.setMasterVolume(it) }
                                }
                                Spacer(Modifier.width(8.dp))
                                transposeButtons()
                            }
                            Row(
                                Modifier.scrollEdgeFadeHorizontal(),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                speedButtons()
                                Spacer(Modifier.width(8.dp))
                                clearButton()
                            }
                        }
                    }
                }
                }
            }
            // DAW 框架：标尺行 + 轨道头/时间轴行
            DawFrame(
                kind = kind,
                state = state,
                parsed = parsed,
                positionState = positionState,
                duration = duration,
                beatGrid = beatGrid,
                channelRow = channelRow,
                densityBuckets = densityBuckets,
                activeChannels = activeChannels,
                hScroll = hScroll,
                vScroll = vScroll,
                effectivePx = effectivePx,
                drawBeats = drawBeats,
                barStep = barStep,
                labelStep = labelStep,
                bpmNow = bpmNow,
                barNow = barNow,
                beatNow = beatNow,
                onViewportWidth = { viewportW = it },
                onSeekAt = { currentSeekAt(it) },
                onPinch = { ratio, cx, panX, panY ->
                    currentPinch(ratio, cx, panX, panY)
                },
                modifier = Modifier.weight(1f).fillMaxWidth(),
            )
        }
    }
}

/**
 * 每轨独立高度持久化（与 iOS 对等）：SharedPreferences
 * `ui2_shell` 键 `dawTrackHeightsV1`，JSON 对象
 * `{"通道号": 高度dp}`，没调过的通道不入表、用均分默认高。
 * 单例状态供音轨/混音/卷帘三个 DawFrame 共用，任一处
 * 调高其余面板即时同步。存值只做绝对钳制（36..320，
 * 同 iOS clamp 下限口径）；生效时再按轨道头内容下限
 * （宽头 134 / 窄头 156）钳制，宽窄切换不丢已调高度。
 * 拖动中走 DawFrame 本地 live 值，松手才落盘。
 */
private object Ui2DawTrackHeightStore {
    private const val PREFS = "ui2_shell"
    private const val KEY = "dawTrackHeightsV1"
    const val MAX_DP = 320f

    var heights by mutableStateOf<Map<Int, Float>>(emptyMap())
        private set

    private var appContext: Context? = null

    fun ensureInit(context: Context) {
        if (appContext != null) return
        val ctx = context.applicationContext
        appContext = ctx
        val raw = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .getString(KEY, null) ?: return
        heights = runCatching {
            val obj = JSONObject(raw)
            val result = mutableMapOf<Int, Float>()
            for (key in obj.keys()) {
                val channel = key.toIntOrNull() ?: continue
                if (channel < 0) continue
                val value = obj.optDouble(key, Double.NaN)
                if (value.isFinite()) {
                    result[channel] = value.toFloat()
                        .coerceIn(36f, MAX_DP)
                }
            }
            result
        }.getOrDefault(emptyMap())
    }

    fun persist(channel: Int, heightDp: Float) {
        if (!heightDp.isFinite()) return
        heights = heights + (channel to heightDp.coerceIn(36f, MAX_DP))
        write()
    }

    fun reset(channel: Int) {
        if (channel !in heights) return
        heights = heights - channel
        write()
    }

    private fun write() {
        val ctx = appContext ?: return
        val obj = JSONObject()
        for ((channel, heightDp) in heights) {
            obj.put(channel.toString(), heightDp.toDouble())
        }
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit().putString(KEY, obj.toString()).apply()
    }
}

/**
 * 轨道底边把手（时间轴侧整宽 20dp 命中带，居中短胶囊
 * 示意，与 iOS lane 把手同口径）：上下拖 1:1 只调这条
 * 轨，双击回默认高，带内点按不 seek。拖动与双击同
 * 一个 pointerInput 状态机判定，不叠 detectTapGestures
 * （内层先消费 down 会让拖动整条失效，见 WindowFrame
 * windowDragGesture 先例）。横向主导或第二指介入（捏合）
 * 时拒绝接管且不消费，事件留给下层滚动/捏合；纵向
 * 激活阈值 2dp 小于系统 touchSlop，先于滚动层消费
 * 位移，滚动不会被带起来。位移用 positionChange 累计：
 * 把手随轨高移动时 Compose 已把 previousPosition 变换
 * 到当前布局帧，累计值即手指真实行程，不自反馈抵消。
 */
@Composable
private fun Ui2TrackResizeHandle(
    channel: Int,
    heightDp: Float,
    active: Boolean,
    onResizeStart: () -> Unit,
    onResizeBy: (totalDeltaDp: Float) -> Unit,
    onResizeEnd: (cancelled: Boolean) -> Unit,
    onReset: () -> Unit,
    onStep: (direction: Int) -> Unit,
    modifier: Modifier = Modifier,
) {
    val startNow by rememberUpdatedState(onResizeStart)
    val byNow by rememberUpdatedState(onResizeBy)
    val endNow by rememberUpdatedState(onResizeEnd)
    val resetNow by rememberUpdatedState(onReset)
    val stepNow by rememberUpdatedState(onStep)
    Box(
        modifier
            .fillMaxWidth()
            .height(20.dp)
            .semantics {
                contentDescription = "通道 ${channel + 1} 轨道高度"
                stateDescription =
                    "${heightDp.roundToInt()}dp，上下拖动调整，双击恢复默认"
                customActions = listOf(
                    CustomAccessibilityAction("增高轨道") {
                        stepNow(1); true
                    },
                    CustomAccessibilityAction("降低轨道") {
                        stepNow(-1); true
                    },
                )
            }
            .pointerInput(channel) {
                // 拖动中手势被取消（把手被剔除/面板切换）
                // 也要回调收尾，否则 resizingChannel 残留
                // 会把滚动永久锁死；取消按未落盘回滚。
                var dragActivated = false
                try {
                awaitPointerEventScope {
                    var lastTapTime = 0L
                    var lastTapPos = Offset.Zero
                    while (true) {
                        val down = awaitPointerEvent().changes
                            .firstOrNull { it.changedToDown() }
                            ?: continue
                        if (down.isConsumed) continue
                        val downTime = down.uptimeMillis
                        val downPos = down.position
                        var total = Offset.Zero
                        var activated = false
                        var rejected = false
                        var done = false
                        while (!done) {
                            val event = awaitPointerEvent()
                            val change = event.changes
                                .firstOrNull { it.id == down.id }
                            if (change == null) {
                                if (activated) {
                                    dragActivated = false
                                    endNow(true)
                                }
                                done = true
                            } else if (!change.pressed) {
                                when {
                                    activated -> {
                                        change.consume()
                                        dragActivated = false
                                        endNow(
                                            event.type !=
                                                PointerEventType.Release,
                                        )
                                        lastTapTime = 0L
                                    }
                                    rejected -> Unit
                                    event.type ==
                                        PointerEventType.Release -> {
                                        // 带内点按一律消费抬起，
                                        // 不让下层 tap 误 seek；
                                        // 短点按再判双击回默认
                                        change.consume()
                                        val isTap =
                                            change.uptimeMillis -
                                                downTime <=
                                                viewConfiguration
                                                    .longPressTimeoutMillis
                                        if (isTap &&
                                            downTime - lastTapTime in
                                            1..viewConfiguration
                                                .doubleTapTimeoutMillis &&
                                            (downPos - lastTapPos)
                                                .getDistance() <=
                                            viewConfiguration.touchSlop * 2
                                        ) {
                                            lastTapTime = 0L
                                            resetNow()
                                        } else if (isTap) {
                                            lastTapTime = downTime
                                            lastTapPos = downPos
                                        } else {
                                            lastTapTime = 0L
                                        }
                                    }
                                    else -> change.consume()
                                }
                                done = true
                            } else {
                                if (!activated &&
                                    event.changes.count { it.pressed } >= 2
                                ) {
                                    // 捏合介入：本指不再调高
                                    rejected = true
                                }
                                if (!rejected) {
                                    total += change.positionChange()
                                    if (!activated) {
                                        val slop =
                                            viewConfiguration.touchSlop
                                        when {
                                            kotlin.math.abs(total.x) > slop &&
                                                kotlin.math.abs(total.x) >
                                                kotlin.math.abs(total.y) ->
                                                rejected = true
                                            kotlin.math.abs(total.y) >=
                                                2.dp.toPx() &&
                                                kotlin.math.abs(total.y) >=
                                                kotlin.math.abs(total.x) -> {
                                                activated = true
                                                dragActivated = true
                                                startNow()
                                                change.consume()
                                                byNow(total.y.toDp().value)
                                            }
                                        }
                                    } else {
                                        change.consume()
                                        byNow(total.y.toDp().value)
                                    }
                                }
                            }
                        }
                    }
                }
                } finally {
                    if (dragActivated) {
                        dragActivated = false
                        endNow(true)
                    }
                }
            },
        contentAlignment = Alignment.Center,
    ) {
        Box(
            Modifier
                .width(if (active) 56.dp else 40.dp)
                .height(4.dp)
                .clip(Ui2CapsuleShape)
                .background(
                    if (active) {
                        Win.Accent
                    } else {
                        Win.TextDim.copy(alpha = 0.55f)
                    },
                ),
        )
    }
}

/**
 * DAW 框架：顶部标尺（小节号/时间/拍刻度/播放头三角）+ 左固定轨道头 +
 * 右时间轴。时间轴用视口大小 Canvas 按滚动偏移只画可见窗（音符二分定位），
 * 上层透明滚动层提供原生横/纵滚动与惯性，点按跳转、双指捏合缩放。
 * 播放头在标尺与轨道区同 x 贯通全高。
 */
@Composable
private fun DawFrame(
    kind: Ui2DawKind,
    state: CorePlayerState,
    parsed: CoreParsed,
    positionState: State<Double>,
    duration: Double,
    beatGrid: Ui2BeatGrid,
    channelRow: Map<Int, Int>,
    densityBuckets: Map<Int, FloatArray>,
    activeChannels: Set<Int>,
    hScroll: androidx.compose.foundation.ScrollState,
    vScroll: androidx.compose.foundation.ScrollState,
    effectivePx: Float,
    drawBeats: Boolean,
    barStep: Int,
    labelStep: Int,
    bpmNow: Int,
    barNow: Int,
    beatNow: Int,
    onViewportWidth: (Int) -> Unit,
    onSeekAt: (Float) -> Unit,
    onPinch: (Float, Float, Float, Float) -> Unit,
    modifier: Modifier = Modifier,
) {
    val scope = rememberCoroutineScope()
    val densityPx = LocalDensity.current.density
    val scrollX = hScroll.value
    val scrollY = vScroll.value
    val hMax = hScroll.maxValue
    val vMax = vScroll.maxValue
    val pxPerSecPx = effectivePx * densityPx
    val mutedSet = state.mutedChannels
    val soloSet = state.soloChannels
    val abStart = state.abStart
    val abEnd = state.abEnd
    val barPaint = remember {
        android.graphics.Paint().apply { isAntiAlias = true }
    }
    val timePaint = remember {
        android.graphics.Paint().apply { isAntiAlias = true }
    }
    val density = LocalDensity.current
    val barTextPx = with(density) { 11.sp.toPx() }
    val timeTextPx = with(density) { 9.sp.toPx() }
    val frameShape = MochiRoundedRectangle(16.dp)
    // 逐轨调高：已存高度（单例 store，三面板同步）+
    // 拖动中 live 值（松手才落盘）+ 正在调的通道
    // （非空即锁滚动，见滚动层 enabled 与各手势守卫）。
    val context = LocalContext.current
    remember(context) { Ui2DawTrackHeightStore.ensureInit(context) }
    val storedHeights = Ui2DawTrackHeightStore.heights
    var liveHeights by remember {
        mutableStateOf<Map<Int, Float>>(emptyMap())
    }
    var resizingChannel by remember { mutableStateOf<Int?>(null) }
    var resizeBaseDp by remember { mutableFloatStateOf(0f) }
    val resizingNow by rememberUpdatedState(resizingChannel)

    // DAW 框架外框：MochiSurface 换芯（原自绘 clip+
    // background+border）；内层 BoxWithConstraints 尺寸
    // 口径不变，画布/标尺/轨道头原样。
    MochiSurface(
        modifier = modifier,
        shape = frameShape,
        color = Ui2.CardFill,
        contentColor = Win.TextMain,
    ) {
    BoxWithConstraints(Modifier.fillMaxSize()) {
        // 轨道头随窗宽分档且不超窗宽 46%：旧版手机写死 184dp，
        // 360dp 窗时间轴只剩 176dp；超宽屏又封顶 256dp 名称常省略。
        val headerTier = when {
            maxWidth >= 1400.dp -> 288.dp
            maxWidth >= 1080.dp -> 264.dp
            maxWidth >= 900.dp -> 248.dp
            maxWidth >= 720.dp -> 228.dp
            maxWidth >= 600.dp -> 208.dp
            else -> 184.dp
        }
        val headerW = minOf(headerTier, maxWidth * 0.46f)
            .coerceAtLeast(148.dp)
        // M/S/试听（48+4+48+4+48=152dp）与名称同行须
        // 轨道头 ≥256dp，名称才剩约 70dp；以下走窄头两行
        val wideHeader = headerW >= 256.dp
        val rulerH = if (maxWidth >= 1080.dp) 36.dp else 32.dp
        // 行高密度：矮窗（横屏分屏）紧凑、高窗舒展；
        // 通道少时撑满轨道区（封顶防单行过高），通道多时
        // 压到内容下限多露几行，再多才纵滚。
        // 行高对齐轨道头内容（旧 64–96dp 装不下溢出裁切）：
        // 宽头 = 内边距 8 + M/S 行 48 + 间隔 2 + 双滑杆
        // 36×2 = 130dp，取 134 留字号缩放余量；窄头多
        // 名称行约 18 + 间隔 3 = 151dp，取 156。矮窗
        // 不再负调压行，通道多靠纵滚；高窗 +8 舒展。
        val contentRowH = if (wideHeader) 134.dp else 156.dp
        val baseRowH = contentRowH +
            if (maxHeight >= 900.dp) 8.dp else 0.dp
        val minRowH = contentRowH
        val maxRowH = maxOf(
            baseRowH * 1.5f,
            if (kind == Ui2DawKind.TRACKS) 132.dp else 148.dp,
        )
        val lanesH = (maxHeight - rulerH).coerceAtLeast(minRowH)
        // 默认行高（没调过的轨）：可用高均分，钳在内容
        // 下限与舒展上限之间，口径与逐轨调高前一致。
        val defaultRowH = if (parsed.channels.isNotEmpty()) {
            (lanesH / parsed.channels.size).coerceIn(minRowH, maxRowH)
        } else {
            baseRowH
        }
        // 逐轨高度：live（拖动中）> 已存 > 默认。钳制
        // 口径选「不低于内容下限」一档：下限 = 轨道头
        // 内容高（宽头 134 / 窄头 156，滑杆区不折叠、
        // 不裁切），上限 320dp 防一条轨吃掉整屏。
        fun clampTrackDp(valueDp: Float): Float =
            valueDp.coerceIn(
                contentRowH.value,
                Ui2DawTrackHeightStore.MAX_DP,
            )
        val rowHeights = parsed.channels.map { ch ->
            clampTrackDp(
                liveHeights[ch.channel]
                    ?: storedHeights[ch.channel]
                    ?: defaultRowH.value,
            ).dp
        }
        // 累计偏移：rowTops[i] 为第 i 行顶，末位哨兵
        // rowTops[n] = 内容总高。轨道头 Column 逐行
        // 高度堆叠即同一累计，Canvas 行定位、滚动
        // contentH、把手位置、点按行判定全走此表，
        // 不再有 index * 统一行高。
        val rowTops = ArrayList<androidx.compose.ui.unit.Dp>(
            rowHeights.size + 1,
        ).apply {
            var acc = 0.dp
            add(acc)
            for (h in rowHeights) {
                acc += h
                add(acc)
            }
        }
        val rowHeightsPx = rowHeights.map { it.value * densityPx }
        val rowTopsPx = rowTops.map { it.value * densityPx }
        // 点按/捏合/轨道头拖动的手势闭包在 pointerInput
        // 里跨重组存活，行表与滚动偏移走 updatedState
        // 读最新值，不拿旧行高判行。
        val rowTopsPxNow by rememberUpdatedState(rowTopsPx)
        val scrollYNow by rememberUpdatedState(scrollY)
        val contentW = (duration * effectivePx).dp + 64.dp
        val contentH = if (parsed.channels.isEmpty()) {
            defaultRowH
        } else {
            rowTops.last()
        }
        // 像素列聚合缓存：窗内音数超 4000 才聚合，按滚动/缩放/窗宽
        // 缓存——播放头逐帧移动不重算，翻页/滚动/缩放才重算。
        val timelineWpx = ((maxWidth - headerW).value * densityPx)
            .toInt().coerceAtLeast(1)
        val aggSegments = remember(
            parsed, scrollX, effectivePx, timelineWpx,
        ) {
            val t0 = (scrollX / pxPerSecPx).toDouble()
            val t1 = ((scrollX + timelineWpx) / pxPerSecPx).toDouble()
            val range = parsed.noteRangeIn(t0, t1)
            val count = if (range.isEmpty()) {
                0
            } else {
                range.last - range.first + 1
            }
            if (count > CoreParsed.MAX_DRAW_SEGMENTS) {
                parsed.aggregatedDrawSegments(t0, t1, timelineWpx)
            } else {
                null
            }
        }

        Column(Modifier.fillMaxSize()) {
            // ---- 标尺行 ----
            Row(Modifier.fillMaxWidth().height(rulerH)) {
                val gridLine = Win.GridLine
                Column(
                    Modifier.width(headerW).fillMaxHeight()
                        .background(Win.PanelHigh)
                        .drawBehind {
                            drawLine(
                                gridLine,
                                Offset(0f, size.height - 0.5f),
                                Offset(size.width, size.height - 0.5f),
                                strokeWidth = 1f,
                            )
                            drawLine(
                                gridLine,
                                Offset(size.width - 0.5f, 0f),
                                Offset(size.width - 0.5f, size.height),
                                strokeWidth = 1f,
                            )
                        }
                        .padding(horizontal = 8.dp),
                    verticalArrangement = Arrangement.Center,
                ) {
                    Text(
                        "♩ $bpmNow · ${beatGrid.beatsPerBar}/${beatGrid.beatUnit} 拍号",
                        color = Win.TextMain, fontSize = 12.sp,
                        fontWeight = FontWeight.Bold, maxLines = 1,
                    )
                    Text(
                        "小节 $barNow.$beatNow" +
                            if (beatGrid.derived) " · 拍格推导" else "",
                        color = Win.TextDim, fontSize = 11.sp, maxLines = 1,
                    )
                }
                Box(
                    Modifier.weight(1f).fillMaxHeight()
                        .background(Win.PanelHigh)
                        .pointerInput(parsed) {
                            detectTapGestures { onSeekAt(it.x) }
                        }
                        .pointerInput(parsed) {
                            detectHorizontalDragGestures(
                                onDragStart = { onSeekAt(it.x) },
                                onHorizontalDrag = { change, _ ->
                                    onSeekAt(change.position.x)
                                    change.consume()
                                },
                            )
                        },
                ) {
                    Canvas(Modifier.fillMaxSize()) {
                        // 绘制阶段读逐帧位置：只失效绘制，不重组
                        val position = positionState.value
                        val t0 = scrollX / pxPerSecPx
                        val t1 = (scrollX + size.width) / pxPerSecPx
                        // 拍刻度（四分拍，密度抽稀）
                        if (drawBeats) {
                            var i = beatGrid.beatIndexAt(t0.toDouble())
                            while (i < beatGrid.beatTimes.size) {
                                val bt = beatGrid.beatTimes[i]
                                if (bt > t1) break
                                val x = (bt * pxPerSecPx - scrollX)
                                    .toFloat()
                                drawLine(
                                    Win.TextDim.copy(alpha = 0.30f),
                                    Offset(x, size.height - 7.dp.toPx()),
                                    Offset(x, size.height),
                                    strokeWidth = 1f,
                                )
                                i++
                            }
                        }
                        // 小节线按 beatUnit 折算定位（非 /4 时
                        // 落在四分拍之间，时间插值）
                        var barIndex = (
                            beatGrid.beatIndexAt(t0.toDouble()) /
                                beatGrid.quartersPerBar
                            ).toInt().coerceAtLeast(0)
                        barIndex -= barIndex % barStep
                        while (true) {
                            val bt = beatGrid.barStartTime(barIndex)
                            if (bt > t1) break
                            val x = (bt * pxPerSecPx - scrollX).toFloat()
                            drawLine(
                                Win.TextDim.copy(alpha = 0.55f),
                                Offset(x, size.height - 12.dp.toPx()),
                                Offset(x, size.height),
                                strokeWidth = 1.5f,
                            )
                            if (barIndex % labelStep == 0 &&
                                x >= 0f && x < size.width - 24.dp.toPx()
                            ) {
                                barPaint.textSize = barTextPx
                                barPaint.color = Win.TextMain.toArgb()
                                barPaint.isFakeBoldText = true
                                drawContext.canvas.nativeCanvas.drawText(
                                    "${barIndex + 1}",
                                    x + 4.dp.toPx(), 13.dp.toPx(), barPaint,
                                )
                                timePaint.textSize = timeTextPx
                                timePaint.color = Win.TextDim.toArgb()
                                drawContext.canvas.nativeCanvas.drawText(
                                    coreFormatTime(bt),
                                    x + 4.dp.toPx(), 25.dp.toPx(), timePaint,
                                )
                            }
                            barIndex += barStep
                        }
                        // AB 循环标记
                        if (abStart != null && abEnd != null) {
                            for ((t, label) in listOf(abStart to "A", abEnd to "B")) {
                                val x = (t * pxPerSecPx - scrollX).toFloat()
                                if (x in -8f..size.width + 8f) {
                                    drawLine(
                                        Ui2.Accent, Offset(x, 0f),
                                        Offset(x, size.height),
                                        strokeWidth = 1.5f,
                                    )
                                    barPaint.textSize = barTextPx
                                    barPaint.color = Ui2.Accent.toArgb()
                                    barPaint.isFakeBoldText = true
                                    drawContext.canvas.nativeCanvas.drawText(
                                        label, x + 3.dp.toPx(),
                                        13.dp.toPx(), barPaint,
                                    )
                                }
                            }
                        }
                        drawLine(
                            Win.GridLine,
                            Offset(0f, size.height - 0.5f),
                            Offset(size.width, size.height - 0.5f),
                            strokeWidth = 1f,
                        )
                        // 播放头三角 + 竖线（与轨道区同 x 贯通）
                        val px = (position * pxPerSecPx - scrollX).toFloat()
                        if (px in -8f..size.width + 8f) {
                            val tri = androidx.compose.ui.graphics.Path()
                            tri.moveTo(px - 6.dp.toPx(), 0f)
                            tri.lineTo(px + 6.dp.toPx(), 0f)
                            tri.lineTo(px, 9.dp.toPx())
                            tri.close()
                            drawPath(tri, Win.Playhead)
                            drawLine(
                                Win.Playhead, Offset(px, 0f),
                                Offset(px, size.height),
                                strokeWidth = 2.dp.toPx(),
                            )
                        }
                    }
                }
            }
            // ---- 轨道头 + 时间轴行 ----
            Row(Modifier.weight(1f).fillMaxWidth()) {
                Box(
                    Modifier.width(headerW).fillMaxHeight().clipToBounds()
                        .pointerInput(parsed) {
                            detectVerticalDragGestures(
                                onVerticalDrag = { change, dragAmount ->
                                    // 调高时锁滚动：轨道头
                                    // 纵拖不带滚时间轴
                                    if (resizingNow == null) {
                                        scope.launch {
                                            vScroll.scrollBy(-dragAmount)
                                        }
                                    }
                                    change.consume()
                                },
                            )
                        },
                ) {
                    Column(
                        Modifier.fillMaxWidth()
                            .offset { IntOffset(0, -vScroll.value) },
                    ) {
                        parsed.channels.forEachIndexed { index, ch ->
                            Ui2TrackHeader(
                                ch = ch,
                                rowIndex = index,
                                // 逐轨高度堆叠 = rowTops
                                // 累计，底边与 Canvas 行底齐
                                rowHeight = rowHeights[index],
                                wide = wideHeader,
                                muted = ch.channel in mutedSet,
                                solo = ch.channel in soloSet,
                                active = ch.channel in activeChannels,
                                volume = state.channelUserVolumes[ch.channel]
                                    ?: 1f,
                                pan = state.channelUserPans[ch.channel] ?: 0f,
                                onPreview = {
                                    val note = parsed
                                        .notesByChannel[ch.channel]
                                        ?.firstOrNull()
                                    CorePlayer.previewNote(
                                        ch.channel, ch.program,
                                        note?.pitch
                                            ?: if (ch.isDrums) 36 else 60,
                                    )
                                },
                            )
                        }
                    }
                }
                Box(
                    Modifier.weight(1f).fillMaxHeight()
                        // 把手带跨行底边 ±10dp，裁在轨道区
                        // 内不盖标尺行
                        .clipToBounds()
                        .onSizeChanged { onViewportWidth(it.width) },
                ) {
                    Canvas(Modifier.fillMaxSize()) {
                        val position = positionState.value
                        val t0 = (scrollX / pxPerSecPx).toDouble()
                        val t1 = ((scrollX + size.width) / pxPerSecPx)
                            .toDouble()
                        // 行底色 + 密度波形 + 卷帘八度线
                        parsed.channels.forEachIndexed { index, ch ->
                            val rowHpx = rowHeightsPx[index]
                            val rowY = rowTopsPx[index] - scrollY
                            if (rowY + rowHpx < 0f || rowY > size.height) {
                                return@forEachIndexed
                            }
                            drawRect(
                                if (index % 2 == 0) {
                                    Win.LaneEven
                                } else {
                                    Win.LaneOdd
                                },
                                topLeft = Offset(0f, rowY),
                                size = Size(size.width, rowHpx),
                            )
                            val color = ui2TrackColor(ch.channel % 16)
                            val buckets = densityBuckets[ch.channel]
                            if (buckets != null) {
                                val bucketDur = duration / buckets.size
                                val bw = (bucketDur * pxPerSecPx).toFloat()
                                val i0 = (t0 / bucketDur).toInt()
                                    .coerceIn(0, buckets.size - 1)
                                val i1 = (t1 / bucketDur).toInt()
                                    .coerceIn(0, buckets.size - 1)
                                val alpha = when {
                                    ch.channel in mutedSet -> 0.07f
                                    kind == Ui2DawKind.ROLL -> 0.10f
                                    else -> 0.20f
                                }
                                for (bi in i0..i1) {
                                    val v = buckets[bi]
                                    if (v <= 0.01f) continue
                                    val h = v * rowHpx * 0.74f
                                    drawRoundRect(
                                        color = color.copy(alpha = alpha),
                                        topLeft = Offset(
                                            (bi * bucketDur * pxPerSecPx -
                                                scrollX).toFloat(),
                                            rowY + (rowHpx - h) / 2f,
                                        ),
                                        size = Size(
                                            (bw - 1f).coerceAtLeast(1f), h,
                                        ),
                                        cornerRadius = CornerRadius(2f, 2f),
                                    )
                                }
                            }
                            if (kind == Ui2DawKind.ROLL) {
                                val range = parsed.pitchRangeByChannel[
                                    ch.channel]
                                if (range != null) {
                                    val lo = range.first
                                    val hi = range.last
                                    var c = ((lo + 11) / 12) * 12
                                    while (c <= hi) {
                                        val frac = (c - lo).toFloat() /
                                            (hi - lo).coerceAtLeast(1)
                                        val y = rowY + 3.dp.toPx() +
                                            (1f - frac) *
                                            (rowHpx - 6.dp.toPx())
                                        drawLine(
                                            // 八度线：浅色白线不可见，走墨色
                                            Win.TextMain.copy(alpha = 0.10f),
                                            Offset(0f, y),
                                            Offset(size.width, y),
                                            strokeWidth = 1f,
                                        )
                                        c += 12
                                    }
                                }
                            }
                            drawLine(
                                Win.GridLine,
                                Offset(0f, rowY + rowHpx - 0.5f),
                                Offset(size.width, rowY + rowHpx - 0.5f),
                                strokeWidth = 1f,
                            )
                        }
                        // AB 循环区底纹
                        if (abStart != null && abEnd != null && abEnd > abStart) {
                            val x0 = (abStart * pxPerSecPx - scrollX).toFloat()
                            val x1 = (abEnd * pxPerSecPx - scrollX).toFloat()
                            drawRect(
                                Ui2.Accent.copy(alpha = 0.10f),
                                topLeft = Offset(x0, 0f),
                                size = Size(x1 - x0, size.height),
                            )
                        }
                        // 拍竖网格（四分拍）
                        if (drawBeats) {
                            var gi = beatGrid.beatIndexAt(t0)
                            while (gi < beatGrid.beatTimes.size) {
                                val bt = beatGrid.beatTimes[gi]
                                if (bt > t1) break
                                val x = (bt * pxPerSecPx - scrollX)
                                    .toFloat()
                                drawLine(
                                    Win.GridLine.copy(alpha = 0.40f),
                                    Offset(x, 0f),
                                    Offset(x, size.height),
                                    strokeWidth = 1f,
                                )
                                gi++
                            }
                        }
                        // 小节竖线按 beatUnit 折算定位
                        var gBar = (
                            beatGrid.beatIndexAt(t0) /
                                beatGrid.quartersPerBar
                            ).toInt().coerceAtLeast(0)
                        gBar -= gBar % barStep
                        while (true) {
                            val bt = beatGrid.barStartTime(gBar)
                            if (bt > t1) break
                            val x = (bt * pxPerSecPx - scrollX).toFloat()
                            drawLine(
                                Win.GridLine.copy(alpha = 0.85f),
                                Offset(x, 0f), Offset(x, size.height),
                                strokeWidth = 1.5f,
                            )
                            gBar += barStep
                        }
                        // 音符块：按通道行，行内按音高纵向定位，只画可见窗。
                        // 窗内音数超 4000 时走像素列聚合（段数恒 <=4000/帧，
                        // 扫描封顶+长音侧表，见 CoreParsed.aggregatedDrawSegments），
                        // 正常密度保持逐音精确绘制与发声描边。
                        val noteRange = parsed.noteRangeIn(t0, t1)
                        if (aggSegments != null) {
                            for (seg in aggSegments) {
                                val row = channelRow[seg.channel] ?: continue
                                val rowHpx = rowHeightsPx[row]
                                val rowY = rowTopsPx[row] - scrollY
                                if (rowY + rowHpx < 0f ||
                                    rowY > size.height
                                ) {
                                    continue
                                }
                                val range = parsed.pitchRangeByChannel[
                                    seg.channel] ?: (seg.pitch..seg.pitch)
                                val lo = range.first
                                val hi = range.last
                                val span = (hi - lo + 1).coerceAtLeast(1)
                                val noteH = (rowHpx / (span + 2) * 0.9f)
                                    .coerceIn(
                                        if (kind == Ui2DawKind.ROLL) {
                                            4.dp.toPx()
                                        } else {
                                            3.dp.toPx()
                                        },
                                        rowHpx * 0.36f,
                                    )
                                val frac = (seg.pitch - lo).toFloat() /
                                    (hi - lo).coerceAtLeast(1)
                                val y = rowY + 3.dp.toPx() + (1f - frac) *
                                    (rowHpx - 6.dp.toPx() - noteH)
                                val x = (seg.start * pxPerSecPx - scrollX)
                                    .toFloat()
                                val w = ((seg.end - seg.start) * pxPerSecPx)
                                    .toFloat()
                                    .coerceAtLeast(2.5.dp.toPx())
                                val sounding = position >= seg.start &&
                                    position < seg.end
                                val alpha = when {
                                    seg.channel in mutedSet -> 0.22f
                                    soloSet.isNotEmpty() &&
                                        seg.channel !in soloSet -> 0.30f
                                    sounding -> 1f
                                    kind == Ui2DawKind.ROLL ->
                                        0.55f + 0.40f * (seg.velocity / 127f)
                                    else -> 0.80f
                                }
                                drawRoundRect(
                                    color = ui2TrackColor(
                                        seg.channel % 16
                                    ).copy(alpha = alpha),
                                    topLeft = Offset(x, y),
                                    size = Size(w, noteH),
                                    cornerRadius = CornerRadius(2.5f, 2.5f),
                                )
                            }
                        } else if (!noteRange.isEmpty()) {
                            for (ni in noteRange) {
                                val n = parsed.notes[ni]
                                if (n.end < t0 || n.start > t1) continue
                                val row = channelRow[n.channel] ?: continue
                                val rowHpx = rowHeightsPx[row]
                                val rowY = rowTopsPx[row] - scrollY
                                if (rowY + rowHpx < 0f ||
                                    rowY > size.height
                                ) {
                                    continue
                                }
                                val range = parsed.pitchRangeByChannel[
                                    n.channel] ?: (n.pitch..n.pitch)
                                val lo = range.first
                                val hi = range.last
                                val span = (hi - lo + 1).coerceAtLeast(1)
                                val noteH = (rowHpx / (span + 2) * 0.9f)
                                    .coerceIn(
                                        if (kind == Ui2DawKind.ROLL) {
                                            4.dp.toPx()
                                        } else {
                                            3.dp.toPx()
                                        },
                                        rowHpx * 0.36f,
                                    )
                                val frac = (n.pitch - lo).toFloat() /
                                    (hi - lo).coerceAtLeast(1)
                                val y = rowY + 3.dp.toPx() + (1f - frac) *
                                    (rowHpx - 6.dp.toPx() - noteH)
                                val x = (n.start * pxPerSecPx - scrollX)
                                    .toFloat()
                                val w = ((n.end - n.start) * pxPerSecPx)
                                    .toFloat()
                                    .coerceAtLeast(2.5.dp.toPx())
                                val sounding = position >= n.start &&
                                    position < n.end
                                val alpha = when {
                                    n.channel in mutedSet -> 0.22f
                                    soloSet.isNotEmpty() &&
                                        n.channel !in soloSet -> 0.30f
                                    sounding -> 1f
                                    kind == Ui2DawKind.ROLL ->
                                        0.55f + 0.40f * (n.velocity / 127f)
                                    else -> 0.80f
                                }
                                val color = ui2TrackColor(n.channel % 16)
                                drawRoundRect(
                                    color = color.copy(alpha = alpha),
                                    topLeft = Offset(x, y),
                                    size = Size(w, noteH),
                                    cornerRadius = CornerRadius(2.5f, 2.5f),
                                )
                                if (sounding) {
                                    drawRoundRect(
                                        // 发声描边：深色近白、浅色深墨
                                        color = Win.TextMain.copy(alpha = 0.85f),
                                        topLeft = Offset(x, y),
                                        size = Size(w, noteH),
                                        cornerRadius = CornerRadius(2.5f, 2.5f),
                                        style = androidx.compose.ui.graphics
                                            .drawscope.Stroke(1.2f),
                                    )
                                }
                            }
                        }
                        // 播放头贯通全高
                        val px = (position * pxPerSecPx - scrollX).toFloat()
                        if (px in -8f..size.width + 8f) {
                            drawLine(
                                Win.Playhead.copy(alpha = 0.18f),
                                Offset(px, 0f), Offset(px, size.height),
                                strokeWidth = 5.dp.toPx(),
                            )
                            drawLine(
                                Win.Playhead,
                                Offset(px, 0f), Offset(px, size.height),
                                strokeWidth = 2.dp.toPx(),
                            )
                        }
                        // 滚动指示条（横/纵）
                        if (hMax > 0) {
                            val thumbW = size.width * size.width /
                                (size.width + hMax)
                            val thumbX = (size.width - thumbW) *
                                scrollX / hMax
                            drawRoundRect(
                                Win.TextDim.copy(alpha = 0.45f),
                                topLeft = Offset(
                                    thumbX, size.height - 5.dp.toPx(),
                                ),
                                size = Size(thumbW, 3.dp.toPx()),
                                cornerRadius = CornerRadius(2f, 2f),
                            )
                        }
                        if (vMax > 0) {
                            val thumbH = size.height * size.height /
                                (size.height + vMax)
                            val thumbY = (size.height - thumbH) *
                                scrollY / vMax
                            drawRoundRect(
                                Win.TextDim.copy(alpha = 0.45f),
                                topLeft = Offset(
                                    size.width - 5.dp.toPx(), thumbY,
                                ),
                                size = Size(3.dp.toPx(), thumbH),
                                cornerRadius = CornerRadius(2f, 2f),
                            )
                        }
                    }
                    if (parsed.channels.isEmpty()) {
                        Text(
                            "本曲无音符通道",
                            color = Win.TextDim, fontSize = 13.sp,
                            modifier = Modifier.align(Alignment.Center),
                        )
                    }
                    // 透明滚动层：原生横/纵滚动+惯性，点按跳转，双指捏合缩放
                    Box(
                        Modifier.fillMaxSize()
                            // 调高时锁滚动：横/纵滚动层
                            // 一并禁用，把手拖动不带滚
                            .scrollEdgeFadeVertical(
                                vScroll,
                                enabled = resizingChannel == null,
                            )
                            .scrollEdgeFadeHorizontal(
                                hScroll,
                                enabled = resizingChannel == null,
                            )
                            .pointerInput(parsed) {
                                awaitPointerEventScope {
                                    while (true) {
                                        val event = awaitPointerEvent()
                                        val pressed = event.changes
                                            .filter { it.pressed }
                                        if (pressed.size >= 2 &&
                                            resizingNow == null
                                        ) {
                                            var prevDist = (pressed[0].position -
                                                pressed[1].position)
                                                .getDistance()
                                            var prevCentroid =
                                                (pressed[0].position +
                                                    pressed[1].position) / 2f
                                            pressed.forEach { it.consume() }
                                            while (true) {
                                                val e2 = awaitPointerEvent()
                                                val p2 = e2.changes
                                                    .filter { it.pressed }
                                                if (p2.size < 2) {
                                                    e2.changes.forEach {
                                                        it.consume()
                                                    }
                                                    break
                                                }
                                                val dist = (p2[0].position -
                                                    p2[1].position)
                                                    .getDistance()
                                                val centroid =
                                                    (p2[0].position +
                                                        p2[1].position) / 2f
                                                val ratio = if (prevDist > 0f) {
                                                    dist / prevDist
                                                } else {
                                                    1f
                                                }
                                                onPinch(
                                                    ratio, centroid.x,
                                                    centroid.x - prevCentroid.x,
                                                    centroid.y - prevCentroid.y,
                                                )
                                                prevDist = dist
                                                prevCentroid = centroid
                                                p2.forEach { it.consume() }
                                            }
                                        }
                                    }
                                }
                            }
                            .pointerInput(parsed) {
                                detectTapGestures { offset ->
                                    // 把手带点按不误 seek：
                                    // 按 rowTops 累计判所在
                                    // 行，落点距该行底边
                                    // ≤10dp 即调高区（把手
                                    // 本身也消费抬起，双保险）
                                    val tops = rowTopsPxNow
                                    val contentY =
                                        offset.y + scrollYNow
                                    var row = 0
                                    while (row < tops.size - 2 &&
                                        contentY >= tops[row + 1]
                                    ) {
                                        row++
                                    }
                                    val rowBottom =
                                        tops.getOrNull(row + 1)
                                    val inHandleBand =
                                        rowBottom != null &&
                                            kotlin.math.abs(
                                                contentY - rowBottom,
                                            ) <= 10.dp.toPx()
                                    if (!inHandleBand) {
                                        onSeekAt(offset.x)
                                    }
                                }
                            },
                    ) {
                        Box(Modifier.width(contentW).height(contentH))
                    }
                    // 每轨底边把手：压在滚动层上，位置走
                    // rowTops 累计底边 - 纵滚偏移，只组合
                    // 与视口相交的把手，免得滚出区的把手
                    // 盖住标尺/邻行抢命中。拖动只改本轨
                    // live 高，松手按通道落盘，双击回默认。
                    parsed.channels.forEachIndexed { index, ch ->
                        val bottomPx = rowTopsPx[index + 1] - scrollY
                        val halfBandPx = 10.dp.value * densityPx
                        // 正在拖的把手不剔除：拖出视口也要
                        // 继续跟手到钳制界，不能半路断手势
                        if (resizingChannel != ch.channel &&
                            (bottomPx < -halfBandPx ||
                                bottomPx > lanesH.value * densityPx +
                                halfBandPx)
                        ) {
                            return@forEachIndexed
                        }
                        // key 按通道保身份：滚动剔除让槽位
                        // 移位时不重启别条轨的手势判定
                        key(ch.channel) {
                        Ui2TrackResizeHandle(
                            channel = ch.channel,
                            heightDp = rowHeights[index].value,
                            active = resizingChannel == ch.channel,
                            onResizeStart = {
                                resizingChannel = ch.channel
                                resizeBaseDp = rowHeights[index].value
                                liveHeights = liveHeights +
                                    (ch.channel to
                                        rowHeights[index].value)
                            },
                            onResizeBy = { totalDeltaDp ->
                                if (resizingChannel == ch.channel) {
                                    liveHeights = liveHeights +
                                        (ch.channel to clampTrackDp(
                                            resizeBaseDp + totalDeltaDp,
                                        ))
                                }
                            },
                            onResizeEnd = { cancelled ->
                                val live = liveHeights[ch.channel]
                                if (!cancelled && live != null) {
                                    Ui2DawTrackHeightStore.persist(
                                        ch.channel,
                                        clampTrackDp(live),
                                    )
                                }
                                liveHeights = liveHeights - ch.channel
                                if (resizingChannel == ch.channel) {
                                    resizingChannel = null
                                }
                            },
                            onReset = {
                                liveHeights = liveHeights - ch.channel
                                Ui2DawTrackHeightStore.reset(ch.channel)
                            },
                            onStep = { direction ->
                                Ui2DawTrackHeightStore.persist(
                                    ch.channel,
                                    clampTrackDp(
                                        rowHeights[index].value +
                                            direction * 12f,
                                    ),
                                )
                            },
                            modifier = Modifier.offset {
                                IntOffset(
                                    0,
                                    (bottomPx - halfBandPx)
                                        .roundToInt(),
                                )
                            },
                        )
                        }
                    }
                }
            }
        }
    }
    }
}

// ---------------- 三面板入口（统一 DAW） ----------------

@Composable
internal fun Ui2TracksPanel(onGoLibrary: () -> Unit) {
    Ui2DawPanel(Ui2DawKind.TRACKS, onGoLibrary)
}

@Composable
internal fun Ui2MixerPanel(onGoLibrary: () -> Unit) {
    Ui2DawPanel(Ui2DawKind.MIXER, onGoLibrary)
}

@Composable
internal fun Ui2RollPanel(onGoLibrary: () -> Unit) {
    Ui2DawPanel(Ui2DawKind.ROLL, onGoLibrary)
}

// ---------------- 五线谱 ----------------

@Composable
internal fun Ui2ScorePanel(
    onGoLibrary: () -> Unit,
    onExportPng: (File, String) -> Unit,
) {
    val state = rememberUi2State()
    val parsed = state.parsed
    val track = state.currentTrack
    if (parsed == null || track == null) {
        Ui2EmptyPanel("未打开曲目", onGoLibrary)
        return
    }
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val positionState = rememberUi2PositionState(state.isPlaying)
    // 谱面绘制量化到 20fps：逐帧位置只失效 Canvas 绘制阶段，
    // 且量化后每秒至多重绘 20 次，不逐帧全页 collect。
    val scorePositionState = remember(positionState) {
        derivedStateOf { (positionState.value * 20).toInt() / 20.0 }
    }
    var channel by remember(parsed) {
        mutableIntStateOf(parsed.channels.firstOrNull()?.channel ?: 0)
    }
    var scale by remember { mutableFloatStateOf(1f) }
    var exporting by remember { mutableStateOf(false) }
    var status by remember { mutableStateOf<String?>(null) }
    var statusError by remember { mutableStateOf(false) }
    val windowSec = 16.0
    // 无 library 参数：原名去哈希前缀，纯哈希名显示「未命名曲目」
    val displayTitle = state.currentDisplayTitle
        ?: ui2TrackDisplayTitle(track.title)
    // ScoreRenderer 仍吃旧 ParsedMidi：从曲目文件后台解析，
    // 按 track.id 缓存，切歌自动重解析；失败显式报错不装空谱。
    var scoreParsed by remember(track.id) {
        mutableStateOf<ParsedMidi?>(null)
    }
    var scoreError by remember(track.id) {
        mutableStateOf<String?>(null)
    }
    LaunchedEffect(track.id) {
        scoreParsed = null
        scoreError = null
        // 双解析降级：core2 已解析本曲，音符超阈值不再让旧
        // 解析器建第二份全量对象图，明示降级（播放/卷帘不受影响）。
        val degrade = ParsedMidi.legacyDegradeReason(parsed.notes.size)
        if (degrade != null) {
            scoreError = degrade
            return@LaunchedEffect
        }
        try {
            scoreParsed = withContext(Dispatchers.IO) {
                ParsedMidi.parse(
                    track.file.readBytes(),
                    noteLimit = ParsedMidi.LEGACY_DUAL_PARSE_NOTE_LIMIT,
                )
            }
        } catch (e: Exception) {
            scoreError = "谱面解析失败：${e.message ?: "未知错误"}"
        }
    }
    val score = scoreParsed
    // 通道选择：宽窗竖排侧栏，窄窗横排顶栏
    val channelPicker: @Composable (Boolean) -> Unit = { vertical ->
        if (vertical) {
            // 侧栏双行行：通道号 + 乐器名省略，不挤成一截
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                for (ch in parsed.channels) {
                    val sel = channel == ch.channel
                    // 通道卡：Mochi 实色按钮换芯（圆角 16 与内层档同），
                    // 选中黑底白字；两行文案左对齐占满宽
                    val chanStyle = MochiButtonStyle.Glass
                    MochiButton(
                        onClick = { channel = ch.channel },
                        modifier = Modifier.fillMaxWidth()
                            .semantics(mergeDescendants = true) {
                                contentDescription =
                                    "通道 ${ch.channel + 1} · " +
                                        ui2InstrumentName(ch)
                                stateDescription =
                                    if (sel) "已选中" else "未选中"
                            },
                        style = chanStyle,
                        colors = MochiButtonDefaults.colors(chanStyle).copy(
                            container = if (sel) {
                                Win.Accent.copy(alpha = 0.32f)
                            } else {
                                Win.GlassFill
                            },
                            content = Win.TextMain,
                            outline = Win.GlassHighlight,
                        ),
                        cornerRadius = 16.dp,
                        contentPadding = PaddingValues(
                            horizontal = 16.dp, vertical = 8.dp,
                        ),
                        minHeight = 48.dp,
                    ) {
                        Column(Modifier.fillMaxWidth()) {
                            Text(
                                "通道 ${ch.channel + 1}",
                                color = Win.TextMain,
                                fontSize = 14.sp,
                                fontWeight = FontWeight.Bold,
                                maxLines = 1,
                            )
                            Text(
                                ui2InstrumentName(ch),
                                color = Win.TextDim,
                                fontSize = 12.sp, maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }
                }
            }
        } else {
            Row(
                Modifier.scrollEdgeFadeHorizontal(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                for (ch in parsed.channels) {
                    Ui2Chip(
                        "通道 ${ch.channel + 1} · ${ui2InstrumentName(ch)}",
                        channel == ch.channel,
                    ) { channel = ch.channel }
                }
            }
        }
    }
    // 位置不作 pointerInput key（重启手势协程致点按失效），
    // 手势内读量化位置真值，与绘制口径一致
    val scaleNow by rememberUpdatedState(scale)
    val scoreBox: @Composable (Modifier) -> Unit = { mod ->
        // 谱面框：MochiSurface 换芯（原自绘 clip+background+
        // border）；点按跳转手势留在内层 Box，画布原样。
        MochiSurface(
            modifier = mod,
            shape = Ui2CardShape,
            color = Ui2AccentStore.monoOr(
                if (Win.isDark) {
                    Color(0xFF241D18).copy(alpha = Ui2WallpaperStore.glassAlpha(0.96f))
                } else {
                    Color(0xFFFFFCF7).copy(alpha = Ui2WallpaperStore.glassAlpha(0.96f))
                },
                Ui2AccentStore.monoCard(Win.isDark)
                    .copy(alpha = Ui2WallpaperStore.glassAlpha(0.96f)),
            ),
            contentColor = Win.TextMain,
        ) {
        Box(
            Modifier.fillMaxSize()
                .pointerInput(score, channel) {
                    if (score == null) return@pointerInput
                    detectTapGestures { offset ->
                        val viewStartNow = (
                            scorePositionState.value - windowSec * 0.25
                            ).coerceAtLeast(0.0)
                        val hit = ScoreRenderer.noteTimeAt(
                            score, channel, viewStartNow, windowSec,
                            size.width.toFloat(), size.height.toFloat(),
                            scaleNow, offset.x, offset.y,
                        )
                        if (hit != null) CorePlayer.seekTo(hit)
                    }
                },
            contentAlignment = Alignment.Center,
        ) {
            if (score != null) {
                Canvas(Modifier.fillMaxSize()) {
                    // 绘制阶段读量化位置：只失效绘制、不重组整屏
                    val position = scorePositionState.value
                    val viewStart = (position - windowSec * 0.25)
                        .coerceAtLeast(0.0)
                    with(drawContext.canvas.nativeCanvas) {
                        ScoreRenderer.draw(
                            this, score, channel, viewStart, windowSec,
                            position, size.width, size.height,
                            Win.isDark, scale,
                        )
                    }
                }
            } else if (scoreError != null) {
                Text(
                    scoreError.orEmpty(),
                    color = Win.Danger,
                    fontSize = 14.sp,
                    modifier = Modifier.padding(24.dp),
                )
            } else {
                // 谱面解析加载：空态 + 不定波浪进度
                Column(
                    Modifier.padding(24.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    MochiEmptyState(
                        title = "谱面解析中…",
                        modifier = Modifier.semantics {
                            liveRegion = LiveRegionMode.Polite
                            contentDescription = "谱面解析中"
                        },
                    )
                    Spacer(Modifier.height(8.dp))
                    MochiWavyProgressBar(
                        progress = null,
                        modifier = Modifier.width(180.dp),
                        color = Win.Accent,
                        trackColor = Win.TextDim.copy(alpha = 0.45f),
                    )
                }
            }
        }
        }
    }
    val scoreControls: @Composable () -> Unit = {
        Ui2SliderRow("谱面缩放", "${(scale * 100).toInt()}%",
            scale, 0.6f..2f) { scale = it }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Ui2PrimaryButton(
                if (exporting) "导出中…" else "导出 PNG 长图",
                enabled = !exporting && score != null,
            ) {
                val exportScore = scoreParsed
                if (exportScore == null) {
                    status = scoreError ?: "谱面尚未解析完成"
                    statusError = true
                } else {
                    exporting = true
                    status = null
                    scope.launch {
                        try {
                            val dir = File(context.cacheDir, "exports")
                                .apply { mkdirs() }
                            val name = displayTitle
                                .replace(Regex("[\\\\/:*?\"<>|]"), "_")
                                .take(60).ifBlank { "乐谱" } + "-五线谱.png"
                            val file = File.createTempFile(
                                "score-", "-$name", dir,
                            )
                            withContext(Dispatchers.Default) {
                                ScoreRenderer.exportPng(
                                    exportScore, channel,
                                    displayTitle, file,
                                )
                            }
                            require(file.length() > 0) { "PNG 为空" }
                            status = "已生成 $name，选择保存位置"
                            statusError = false
                            onExportPng(file, name)
                        } catch (e: Exception) {
                            status = "导出失败：${e.message ?: "未知错误"}"
                            statusError = true
                        } finally {
                            exporting = false
                        }
                    }
                }
            }
            Ui2GhostButton("回开头") { CorePlayer.seekTo(0.0) }
        }
        status?.let {
            Spacer(Modifier.height(8.dp))
            Ui2StatusLine(it, statusError)
        }
    }
    BoxWithConstraints(Modifier.fillMaxSize()) {
        // 侧栏双栏与 PanelMetrics 同源门控：宽 >=700
        // 且高 >=480 且非手机形态
        val wide = maxWidth >= 700.dp && maxHeight >= 480.dp &&
            !LocalPhoneForm.current
        val sidebarW = when {
            maxWidth >= 1400.dp -> 260.dp
            maxWidth >= 1080.dp -> 232.dp
            else -> 196.dp
        }
        Column(
            Modifier.fillMaxSize()
                .padding(if (maxWidth >= 1080.dp) 24.dp else 16.dp),
        ) {
            Ui2SectionHeader("01", displayTitle)
            Spacer(Modifier.height(if (wide) 16.dp else 8.dp))
            if (wide) {
                Row(Modifier.weight(1f).fillMaxWidth()) {
                    Column(
                        Modifier.width(sidebarW).fillMaxHeight()
                            .scrollEdgeFadeVertical(
                                rememberWindowScrollState(
                                    "win-score-sidebar",
                                ),
                            ),
                    ) { channelPicker(true) }
                    Spacer(Modifier.width(16.dp))
                    Column(Modifier.weight(1f).fillMaxHeight()) {
                        scoreBox(Modifier.weight(1f).fillMaxWidth())
                        Spacer(Modifier.height(8.dp))
                        scoreControls()
                    }
                }
            } else {
                channelPicker(false)
                Spacer(Modifier.height(8.dp))
                scoreBox(Modifier.weight(1f).fillMaxWidth())
                Spacer(Modifier.height(8.dp))
                scoreControls()
            }
        }
    }
}
