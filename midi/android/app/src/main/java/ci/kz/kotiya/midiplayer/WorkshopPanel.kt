package ci.kz.kotiya.midiplayer

import android.util.Base64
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
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ci.kz.kotiya.midiplayer.workshop.CommandSyntax
import ci.kz.kotiya.midiplayer.workshop.Estimate
import ci.kz.kotiya.midiplayer.workshop.ExportOptions
import ci.kz.kotiya.midiplayer.workshop.LayoutKind
import ci.kz.kotiya.midiplayer.workshop.MidiEngine
import ci.kz.kotiya.midiplayer.workshop.MidiSong
import ci.kz.kotiya.midiplayer.workshop.MusicExporter
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

// MC 工坊面板：纯深黑 + 绿点缀（不跟随窗口主题，固定配色）。
private val WsBg = Color(0xFF000000)
private val WsPanel = Color(0xFF0D0D0D)
private val WsPanelHigh = Color(0xFF161616)
private val WsBorder = Color(0xFF262626)
private val WsText = Color(0xFFE8E8E8)
private val WsDim = Color(0xFF9A9A9A)
private val WsGreen = Color(0xFF4ADE80)
private val WsGreenDeep = Color(0xFF14532D)

/** 与旧 MC 工坊一致的结构名默认值。 */
private const val WS_STRUCTURE_NAME = "mystructure:音乐"

private enum class WsExportKind(val label: String, val ext: String) {
    MCWORLD("导出 .mcworld", "mcworld"),
    FLAT_ZIP("导出地图 zip", "zip"),
    STRUCTURE("导出 .mcstructure", "mcstructure"),
}

/**
 * MC 工坊：把曲库 MIDI 转成命令方块音乐（.mcworld / 平坦地图 zip / .mcstructure）。
 * 生成在后台线程跑，完成后经 [onExport] 交主界面文件选择器落盘。
 */
@Composable
internal fun WorkshopPanel(
    currentSong: Song?,
    songs: List<Song>,
    onExport: (ByteArray, String) -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()

    // 工坊曲目：默认跟随正在播放的曲目，点选列表后固定为所选。
    var picked by remember { mutableStateOf<Song?>(null) }
    val song = picked ?: currentSong

    var syntax by remember { mutableStateOf(CommandSyntax.NETEASE) }
    var layout by remember { mutableStateOf(LayoutKind.DENSE) }

    var parsed by remember { mutableStateOf<MidiSong?>(null) }
    var parseError by remember { mutableStateOf<String?>(null) }
    var estimate by remember { mutableStateOf<Estimate?>(null) }
    var side by remember { mutableStateOf(16) }

    var exporting by remember { mutableStateOf(false) }
    var progress by remember { mutableStateOf(0f) }
    var stage by remember { mutableStateOf("") }
    var exportJob by remember { mutableStateOf<Job?>(null) }
    var status by remember { mutableStateOf<String?>(null) }

    // 选曲后后台解析（引擎口径：按通道/乐器配音色、量化到游戏刻）。
    LaunchedEffect(song?.id) {
        parsed = null
        estimate = null
        parseError = null
        val target = song ?: return@LaunchedEffect
        val file = target.file
        if (file == null) {
            parseError = "该曲目没有本地文件，无法导出"
            return@LaunchedEffect
        }
        try {
            parsed = withContext(Dispatchers.Default) {
                MidiEngine.parse(file.readBytes(), file.name)
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            parseError = "解析失败：${e.message ?: "未知错误"}"
        }
    }

    fun optionsFor(sideValue: Int): ExportOptions = ExportOptions(
        title = song?.title?.ifBlank { "音乐" } ?: "音乐",
        structureName = WS_STRUCTURE_NAME,
        layout = layout,
        side = sideValue,
        mutedChannels = emptySet(),
        soundOverrides = emptyMap(),
        syntax = syntax,
    )

    // 估算 + 自动占地：先粗估命令块数定边长（塔高 <= 20 的最小候选，
    // 与旧 MC 工坊 autoSide 口径一致），再按该边长估尺寸。
    LaunchedEffect(parsed, layout, syntax) {
        val current = parsed ?: return@LaunchedEffect
        try {
            val (est, chosenSide) = withContext(Dispatchers.Default) {
                val rough = MusicExporter.estimate(current, optionsFor(16))
                val s = MusicExporter.autoSide(rough.blocks, layout)
                MusicExporter.estimate(current, optionsFor(s)) to s
            }
            estimate = est
            side = chosenSide
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            estimate = null
        }
    }

    fun startExport(kind: WsExportKind) {
        val current = parsed ?: return
        if (exporting) return
        val title = (song?.title?.ifBlank { "音乐" } ?: "音乐")
            .replace(Regex("[\\\\/:*?\"<>|]"), "_")
        val fileName = when (kind) {
            WsExportKind.FLAT_ZIP -> "$title-平坦地图.zip"
            else -> "$title.${kind.ext}"
        }
        val options = optionsFor(side)
        exporting = true
        progress = 0f
        stage = "准备导出…"
        status = null
        exportJob = scope.launch {
            try {
                val bytes = withContext(Dispatchers.Default) {
                    val job = currentCoroutineContext()[Job]
                    val checkCancelled: () -> Unit = {
                        if (job?.isCancelled == true) {
                            throw CancellationException("导出已取消")
                        }
                    }
                    var lastFraction = -1f
                    var lastStage = ""
                    val onProgress: (Float, String) -> Unit = { fraction, text ->
                        val clamped = fraction.coerceIn(0f, 1f)
                        if (text != lastStage || clamped - lastFraction >= 0.005f ||
                            clamped >= 1f
                        ) {
                            lastFraction = clamped
                            lastStage = text
                            progress = clamped
                            stage = text
                        }
                    }
                    // level.dat 模板以 Base64 文本随包（assets/level.dat.b64），运行时解码。
                    fun levelDatTemplate(): ByteArray {
                        val b64 = context.assets.open("level.dat.b64")
                            .use { it.readBytes() }
                            .toString(Charsets.UTF_8)
                        return Base64.decode(b64, Base64.DEFAULT)
                    }
                    when (kind) {
                        WsExportKind.MCWORLD -> MusicExporter.buildMcWorld(
                            current, options, levelDatTemplate(),
                            onProgress, checkCancelled,
                        )
                        WsExportKind.FLAT_ZIP -> MusicExporter.buildFlatWorldZip(
                            current, options, levelDatTemplate(),
                            onProgress, checkCancelled,
                        )
                        WsExportKind.STRUCTURE -> MusicExporter.buildStructure(
                            current, options, onProgress, checkCancelled,
                        )
                    }
                }
                progress = 1f
                stage = "生成完成，选择保存位置…"
                onExport(bytes, fileName)
            } catch (e: CancellationException) {
                status = "导出已取消"
            } catch (e: Exception) {
                status = "导出失败：${e.message ?: "未知错误"}"
            } finally {
                exporting = false
                exportJob = null
            }
        }
    }

    Column(
        Modifier.fillMaxSize().background(WsBg)
            .verticalScroll(rememberScrollState())
            .padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        // ---- 当前曲目 ----
        WsSection("工坊曲目") {
            if (song == null) {
                Text(
                    "尚未选曲：先在曲库打开一首，或在下方列表点选。",
                    color = WsDim, fontSize = 13.sp,
                )
            } else {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Box(
                        Modifier.size(8.dp)
                            .background(WsGreen, CircleShape),
                    )
                    Spacer(Modifier.width(8.dp))
                    Column(Modifier.weight(1f)) {
                        Text(
                            song.title, color = WsText, fontSize = 15.sp,
                            fontWeight = FontWeight.Bold, maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Text(song.subtitle, color = WsDim, fontSize = 12.sp)
                    }
                    if (picked != null && currentSong != null &&
                        picked?.id != currentSong.id
                    ) {
                        WsChip("跟随播放", selected = false) { picked = null }
                    }
                }
            }
            parseError?.let {
                Spacer(Modifier.height(6.dp))
                Text(it, color = Color(0xFFF87171), fontSize = 12.sp)
            }
            if (songs.isNotEmpty()) {
                Spacer(Modifier.height(10.dp))
                Column(
                    Modifier.fillMaxWidth().heightIn(max = 176.dp)
                        .verticalScroll(rememberScrollState()),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    for (item in songs) {
                        val isSel = item.id == song?.id
                        Row(
                            Modifier.fillMaxWidth()
                                .clip(RoundedCornerShape(6.dp))
                                .background(
                                    if (isSel) WsGreenDeep else WsPanelHigh,
                                )
                                .clickable(enabled = !exporting) {
                                    picked = item
                                }
                                .padding(horizontal = 10.dp, vertical = 8.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(
                                item.title,
                                color = if (isSel) WsGreen else WsText,
                                fontSize = 13.sp, maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f),
                            )
                            Text(
                                item.subtitle, color = WsDim, fontSize = 11.sp,
                            )
                        }
                    }
                }
            }
        }

        // ---- 声部 ----
        WsSection("声部") {
            val current = parsed
            if (current == null) {
                Text(
                    if (song == null) "选曲后显示声部。" else "解析中…",
                    color = WsDim, fontSize = 13.sp,
                )
            } else {
                Text(
                    "共 ${current.channels.size} 个声部 · " +
                        "${current.notes.size} 个音符 · " +
                        "时长 ${formatTime(current.durationSec)}",
                    color = WsText, fontSize = 13.sp,
                )
                Spacer(Modifier.height(6.dp))
                for (ch in current.channels) {
                    Row(
                        Modifier.fillMaxWidth().padding(vertical = 2.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            "通道 ${ch.channel + 1}",
                            color = WsDim, fontSize = 12.sp,
                            modifier = Modifier.width(64.dp),
                        )
                        Text(
                            ch.defaultSound.label,
                            color = WsGreen, fontSize = 12.sp,
                            modifier = Modifier.width(72.dp),
                        )
                        Text(
                            "${ch.noteCount} 音符",
                            color = WsDim, fontSize = 12.sp,
                        )
                    }
                }
                Spacer(Modifier.height(6.dp))
                Text(
                    "防爆音为引擎内建：同刻同音色音符按能量合并、" +
                        "音量封顶 1.0，多声部叠加不会爆音。",
                    color = WsDim, fontSize = 12.sp,
                )
            }
        }

        // ---- 导出设置 ----
        WsSection("导出设置") {
            Text("命令语法", color = WsDim, fontSize = 12.sp)
            Spacer(Modifier.height(6.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                WsChip("网易版", syntax == CommandSyntax.NETEASE) {
                    syntax = CommandSyntax.NETEASE
                }
                WsChip("国际基岩", syntax == CommandSyntax.INTERNATIONAL) {
                    syntax = CommandSyntax.INTERNATIONAL
                }
            }
            Spacer(Modifier.height(4.dp))
            Text(
                "提示：.mcworld 面向国际基岩，建议选「国际基岩」；" +
                    "地图 zip / 结构文件导入网易版选「网易版」。",
                color = WsDim, fontSize = 11.sp,
            )
            Spacer(Modifier.height(10.dp))
            Text("命令块布局", color = WsDim, fontSize = 12.sp)
            Spacer(Modifier.height(6.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                WsChip("紧凑", layout == LayoutKind.DENSE) {
                    layout = LayoutKind.DENSE
                }
                WsChip("螺旋", layout == LayoutKind.SPIRAL) {
                    layout = LayoutKind.SPIRAL
                }
            }
            Spacer(Modifier.height(10.dp))
            val est = estimate
            Text(
                if (est == null) {
                    "估算：选曲解析后显示命令块数与占地尺寸。"
                } else {
                    "估算：命令块 ${est.blocks} 个 · 事件 ${est.events} 条 · " +
                        "占地 ${est.sizeX}×${est.sizeY}×${est.sizeZ}（边长 $side）"
                },
                color = if (est == null) WsDim else WsGreen,
                fontSize = 13.sp,
            )
        }

        // ---- 导出 ----
        WsSection("导出") {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                for (kind in WsExportKind.entries) {
                    WsExportButton(
                        label = kind.label,
                        enabled = parsed != null && !exporting,
                        modifier = Modifier.weight(1f),
                    ) { startExport(kind) }
                }
            }
            if (exporting) {
                Spacer(Modifier.height(10.dp))
                LinearProgressIndicator(
                    progress = { progress },
                    modifier = Modifier.fillMaxWidth().height(6.dp)
                        .clip(RoundedCornerShape(3.dp)),
                    color = WsGreen,
                    trackColor = WsPanelHigh,
                )
                Spacer(Modifier.height(6.dp))
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        stage, color = WsDim, fontSize = 12.sp,
                        modifier = Modifier.weight(1f),
                    )
                    WsChip("取消", selected = false) { exportJob?.cancel() }
                }
            }
            status?.let {
                Spacer(Modifier.height(8.dp))
                Text(it, color = WsGreen, fontSize = 12.sp)
            }
        }
    }
}

@Composable
private fun WsSection(title: String, content: @Composable () -> Unit) {
    Column(
        Modifier.fillMaxWidth()
            .clip(RoundedCornerShape(8.dp))
            .background(WsPanel)
            .border(1.dp, WsBorder, RoundedCornerShape(8.dp))
            .padding(12.dp),
    ) {
        Text(
            title, color = WsGreen, fontSize = 13.sp,
            fontWeight = FontWeight.Bold,
        )
        Spacer(Modifier.height(8.dp))
        content()
    }
}

@Composable
private fun WsChip(label: String, selected: Boolean, onClick: () -> Unit) {
    Box(
        Modifier.clip(RoundedCornerShape(6.dp))
            .background(if (selected) WsGreenDeep else WsPanelHigh)
            .border(
                1.dp,
                if (selected) WsGreen else WsBorder,
                RoundedCornerShape(6.dp),
            )
            .clickable { onClick() }
            .padding(horizontal = 12.dp, vertical = 7.dp),
    ) {
        Text(
            label,
            color = if (selected) WsGreen else WsText,
            fontSize = 13.sp,
        )
    }
}

@Composable
private fun WsExportButton(
    label: String,
    enabled: Boolean,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    Box(
        modifier.clip(RoundedCornerShape(6.dp))
            .background(if (enabled) WsGreenDeep else WsPanelHigh)
            .border(
                1.dp,
                if (enabled) WsGreen else WsBorder,
                RoundedCornerShape(6.dp),
            )
            .clickable(enabled = enabled) { onClick() }
            .padding(horizontal = 8.dp, vertical = 11.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            label,
            color = if (enabled) WsGreen else WsDim,
            fontSize = 13.sp,
            fontWeight = FontWeight.Bold,
            maxLines = 1,
        )
    }
}
