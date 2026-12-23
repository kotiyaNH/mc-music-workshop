package ci.kz.kotiya.midiplayer.ui2

import android.util.Base64
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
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
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ci.kz.kotiya.midiplayer.ExportHistoryStore
import ci.kz.kotiya.midiplayer.McSimulator3DModule
import ci.kz.kotiya.midiplayer.McSimulatorModule
import ci.kz.kotiya.midiplayer.Song
import ci.kz.kotiya.midiplayer.Win
import ci.kz.kotiya.midiplayer.WorkshopPrefs
import ci.kz.kotiya.midiplayer.isHashLikeTitle
import ci.kz.kotiya.midiplayer.libraryDisplayNames
import ci.kz.kotiya.midiplayer.loadLibraryAliases
import ci.kz.kotiya.midiplayer.workshop.CommandStyle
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
import java.io.File
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * UI2 MC 工坊（安卓全重建路3）：Wallet 层叠彩色步骤卡。
 * 逻辑口径与 iOS/旧版一致：语法三档不强制（显式选择永远
 * 优先，不匹配第一次警告、再点按所选继续）、布局 150k
 * 块拦截、预览与导出同源（同一 ExportOptions 喂估算/
 * 模拟器/导出）、导出真回执（落缓存校验后才交保存框，
 * 记录由主界面保存成功后统一写）。
 */

private enum class Ui2ExportKind(val label: String, val desc: String) {
    FLAT_ZIP("网易版世界 zip", "推荐：导入存档按按钮即播"),
    MCWORLD("国际版 .mcworld", "国际基岩世界"),
    STRUCTURE("结构 .mcstructure", "结构方块加载进已有存档"),
    INJECT("注入存档副本", "选解密存档 zip，原存档不动"),
}

private data class Ui2Step(
    val number: String,
    val title: String,
    val color: Color,
)

private val Ui2Steps = listOf(
    Ui2Step("01", "选曲", Color(0xFF9E2B3F)),
    Ui2Step("02", "命令语法", Color(0xFF9A6212)),
    Ui2Step("03", "声部", Color(0xFF0E5A66)),
    Ui2Step("04", "布局占地", Color(0xFF274B8F)),
    Ui2Step("05", "模拟器预览", Color(0xFF5B3A8E)),
    Ui2Step("06", "导出与注入", Color(0xFF1E6B4A)),
)

@Composable
internal fun Ui2WorkshopPanel(
    currentSong: Song?,
    songs: List<Song>,
    mutedChannels: Set<Int> = emptySet(),
    soloChannels: Set<Int> = emptySet(),
    channelUserVolumes: Map<Int, Float> = emptyMap(),
    transpose: Int = 0,
    savePick: Pair<File, Long>? = null,
    onPickSave: () -> Unit = {},
    onExport: (File, String) -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var tab by rememberSaveable { mutableIntStateOf(0) } // 0流水线 1记录
    var expanded by rememberSaveable { mutableIntStateOf(0) }

    val wsOptions = remember { WorkshopPrefs.loadOptions(context) }
    var pickedId by rememberSaveable { mutableStateOf(wsOptions.pickedSongId) }
    val picked = songs.firstOrNull { it.id == pickedId }
    val song = picked ?: currentSong ?: songs.firstOrNull()
    val displayNames = remember(songs) {
        libraryDisplayNames(songs, loadLibraryAliases(context))
    }
    fun displayTitle(s: Song?): String = s?.let {
        displayNames[it.id]
            ?: if (isHashLikeTitle(it.title)) "未命名曲目" else it.title
    } ?: "音乐"

    var syntaxTick by remember { mutableIntStateOf(0) }
    val commandStyle = remember(syntaxTick) {
        CommandStyle.entries.firstOrNull {
            it.name == WorkshopPrefs.styleName(context)
        } ?: CommandStyle.NETEASE
    }
    val previewSyntax = when (commandStyle) {
        CommandStyle.INTERNATIONAL -> CommandSyntax.INTERNATIONAL
        else -> CommandSyntax.NETEASE
    }
    var mismatchKey by remember { mutableStateOf("") }
    fun setStyle(next: CommandStyle) {
        mismatchKey = ""
        WorkshopPrefs.setSyntax(context, next.name)
        syntaxTick++
    }
    fun effectiveSyntax(kind: Ui2ExportKind): CommandSyntax =
        when (commandStyle) {
            CommandStyle.FOLLOW ->
                commandStyle.resolve(kind == Ui2ExportKind.MCWORLD)
            CommandStyle.NETEASE -> CommandSyntax.NETEASE
            CommandStyle.INTERNATIONAL -> CommandSyntax.INTERNATIONAL
        }
    fun mismatch(kind: Ui2ExportKind): String? {
        if (commandStyle == CommandStyle.FOLLOW) return null
        val eff = effectiveSyntax(kind)
        return when {
            kind == Ui2ExportKind.MCWORLD &&
                eff == CommandSyntax.NETEASE ->
                ".mcworld 是国际格式，你选网易旧语法，国际版可能无声"
            kind != Ui2ExportKind.MCWORLD &&
                eff == CommandSyntax.INTERNATIONAL ->
                "你选国际新语法，网易版导入会无声"
            else -> null
        }
    }

    var layoutName by rememberSaveable { mutableStateOf(wsOptions.layoutName) }
    val layout = LayoutKind.entries.firstOrNull { it.name == layoutName }
        ?: LayoutKind.SPIRAL
    var soundOverrides by remember {
        mutableStateOf<Map<Int, Sound>>(emptyMap())
    }
    var mutedVoices by remember { mutableStateOf<Set<Int>>(emptySet()) }
    var layerEnabled by rememberSaveable {
        mutableStateOf(wsOptions.layerEnabled)
    }
    var layerSoundName by rememberSaveable {
        mutableStateOf(wsOptions.layerSoundName)
    }
    val layerSound = Sound.entries.firstOrNull { it.name == layerSoundName }
        ?: Sound.BELL
    var presetEnabled by rememberSaveable {
        mutableStateOf(wsOptions.presetEnabled)
    }
    var presetBlockId by rememberSaveable {
        mutableStateOf(
            wsOptions.presetBlockId.takeIf { id ->
                HIDDEN_BLOCK_PRESETS.any { it.first == id }
            } ?: "minecraft:structure_block",
        )
    }
    var presetSlot by rememberSaveable { mutableIntStateOf(wsOptions.presetSlot) }
    var presetCount by rememberSaveable {
        mutableIntStateOf(wsOptions.presetCount)
    }
    var applyMixer by rememberSaveable { mutableStateOf(false) }
    var mixerConfirmed by remember { mutableStateOf(false) }
    LaunchedEffect(mutedChannels, soloChannels, channelUserVolumes, applyMixer) {
        mixerConfirmed = false
    }
    LaunchedEffect(
        layoutName, layerEnabled, layerSoundName, presetEnabled,
        presetBlockId, presetSlot, presetCount, pickedId,
    ) {
        WorkshopPrefs.saveOptions(
            context,
            WorkshopPrefs.Options(
                layoutName = layoutName,
                layerEnabled = layerEnabled,
                layerSoundName = layerSoundName,
                presetEnabled = presetEnabled,
                presetBlockId = presetBlockId,
                presetSlot = presetSlot,
                presetCount = presetCount,
                pickedSongId = pickedId,
                showAllExports = wsOptions.showAllExports,
            ),
        )
    }

    var parsed by remember { mutableStateOf<MidiSong?>(null) }
    var parseError by remember { mutableStateOf<String?>(null) }
    var estimate by remember { mutableStateOf<Estimate?>(null) }
    var samples by remember { mutableStateOf<List<String>>(emptyList()) }
    var density by remember { mutableStateOf<List<Float>>(emptyList()) }
    var estimating by remember { mutableStateOf(false) }
    var side by remember { mutableIntStateOf(16) }
    var exporting by remember { mutableStateOf(false) }
    var progress by remember { mutableStateOf(0f) }
    var stage by remember { mutableStateOf("") }
    var exportJob by remember { mutableStateOf<Job?>(null) }
    var status by remember { mutableStateOf<String?>(null) }
    var statusError by remember { mutableStateOf(false) }
    var lastExport by remember { mutableStateOf<Pair<File, String>?>(null) }

    val mixerApplies = applyMixer && song != null &&
        currentSong != null && song.id == currentSong.id

    LaunchedEffect(song?.id) {
        mixerConfirmed = false
        mismatchKey = ""
        lastExport = null
        parsed = null
        estimate = null
        parseError = null
        soundOverrides = emptyMap()
        mutedVoices = emptySet()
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

    fun optionsFor(sideValue: Int): ExportOptions {
        val mixerMuted = if (mixerApplies) {
            val soloMuted = if (soloChannels.isEmpty()) {
                emptySet()
            } else {
                (parsed?.channels?.map { it.channel } ?: emptyList())
                    .filter { it !in soloChannels }.toSet()
            }
            (mutedChannels + soloMuted)
        } else {
            emptySet()
        }
        return ExportOptions(
            title = displayTitle(song)
                .filter { it.code >= 0x20 && it.code != 0x7F }
                .trim().take(512).ifBlank { "音乐" },
            structureName = "mystructure:音乐",
            layout = layout,
            side = sideValue,
            mutedChannels = (mutedVoices + mixerMuted)
                .filter { it in 0..15 }.toSet(),
            transpose = if (mixerApplies) {
                transpose.coerceIn(-48, 48)
            } else {
                0
            },
            channelVolumes = if (mixerApplies) {
                channelUserVolumes
                    .filterKeys { it in 0..15 }
                    .filterValues { it.isFinite() && it != 1f }
                    .mapValues { it.value.toDouble().coerceIn(0.0, 1.0) }
            } else {
                emptyMap()
            },
            soundOverrides = soundOverrides.filterKeys { it in 0..15 },
            layerEnabled = layerEnabled,
            layerSound = layerSound,
            syntax = previewSyntax,
            inventoryPreset = InventoryPreset(
                enabled = presetEnabled,
                blockId = presetBlockId,
                slot = presetSlot.coerceIn(0, 35),
                count = presetCount.coerceIn(1, 64),
            ),
        )
    }

    LaunchedEffect(
        parsed, layout, previewSyntax, soundOverrides, mutedVoices,
        presetEnabled, presetBlockId, presetSlot, presetCount,
        layerEnabled, layerSound, applyMixer, mutedChannels,
        soloChannels, channelUserVolumes, transpose, song?.id,
        currentSong?.id,
    ) {
        val current = parsed
        if (current == null) {
            estimating = false
            estimate = null
            return@LaunchedEffect
        }
        estimating = true
        estimate = null
        lastExport = null
        try {
            val result = withContext(Dispatchers.Default) {
                val rough = MusicExporter.estimate(current, optionsFor(16))
                val s = MusicExporter.autoSide(rough.blocks, layout)
                val opts = optionsFor(s)
                Triple(
                    MusicExporter.estimate(current, opts) to s,
                    MusicExporter.commandPreview(current, opts),
                    MusicExporter.noteDensity(current, opts),
                )
            }
            estimate = result.first.first
            side = result.first.second
            samples = result.second
            density = result.third
            estimating = false
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            estimate = null
            estimating = false
            samples = emptyList()
            density = emptyList()
            status = "估算失败：${e.message ?: "未知错误"}"
            statusError = true
        }
    }

    fun startExport(kind: Ui2ExportKind, saveFile: File? = null): Boolean {
        val current = parsed ?: run {
            status = "先选一首曲目并等解析完成"
            statusError = true
            return false
        }
        if (exporting) return false
        if (estimating || (estimate?.events ?: 0) <= 0) {
            status = if (estimating) {
                "正在按当前设置估算，稍等完成再导出"
            } else {
                "当前设置没有可导出的命令：检查声部是否全关了"
            }
            statusError = true
            return false
        }
        if ((estimate?.blocks ?: 0) > 150_000) {
            status = "命令块 ${estimate?.blocks} 超过 150k 上限，" +
                "关多音色叠加或静音部分声部再导"
            statusError = true
            return false
        }
        val mm = mismatch(kind)
        val key = kind.name + ":" + effectiveSyntax(kind).name
        if (mm != null && mismatchKey != key) {
            mismatchKey = key
            status = "警告：$mm。不会强制改你的选择；" +
                "再点一次按所选语法继续，或回 02 换语法"
            statusError = false
            return false
        }
        val zeroVol = channelUserVolumes.count { it.value <= 0.01f }
        if (mixerApplies && !mixerConfirmed &&
            (mutedChannels.isNotEmpty() || soloChannels.isNotEmpty() ||
                zeroVol > 0)
        ) {
            mixerConfirmed = true
            status = "警告：混音台带入中（静音 ${mutedChannels.size} 轨、" +
                "独奏 ${soloChannels.size} 轨、音量归零 $zeroVol 轨），" +
                "导出会缺声部。再点一次确认，或关带入"
            statusError = false
            return false
        }
        val title = MusicExporter.sanitizeFileBase(
            displayTitle(song).ifBlank { "音乐" }, "音乐",
        )
        val eff = effectiveSyntax(kind)
        val tag = if (eff == CommandSyntax.INTERNATIONAL) {
            "国际新语法"
        } else {
            "网易旧语法"
        }
        val fileName = when (kind) {
            Ui2ExportKind.MCWORLD -> "$title-$tag.mcworld"
            Ui2ExportKind.FLAT_ZIP -> "$title-$tag-平坦地图.zip"
            Ui2ExportKind.STRUCTURE -> "$title-$tag.mcstructure"
            Ui2ExportKind.INJECT -> MusicExporter.sanitizeFileBase(
                saveFile?.nameWithoutExtension ?: title, "存档",
            ) + "-注入音乐-$tag.zip"
        }
        val options = optionsFor(side).copy(
            syntax = eff,
            syntaxAutoDetect = commandStyle == CommandStyle.FOLLOW &&
                kind == Ui2ExportKind.INJECT,
        )
        exporting = true
        progress = 0f
        stage = "准备导出…"
        status = null
        lastExport = null
        exportJob = scope.launch {
            try {
                val cacheDir = File(context.cacheDir, "exports")
                    .apply { mkdirs() }
                val cacheFile = File.createTempFile(
                    "ws-export-", "-" + fileName, cacheDir,
                )
                require(
                    cacheFile.canonicalFile.parentFile ==
                        cacheDir.canonicalFile,
                ) { "导出文件名不合法" }
                var injectNote: String? = null
                val prewritten = withContext(Dispatchers.Default) {
                    val job = currentCoroutineContext()[Job]
                    val checkCancelled: () -> Unit = {
                        if (job?.isCancelled == true) {
                            throw CancellationException("导出已取消")
                        }
                    }
                    var lastFraction = -1f
                    var lastStage = ""
                    val onProgress: (Float, String) -> Unit =
                        { fraction, text ->
                            val clamped = fraction.coerceIn(0f, 1f)
                            if (text != lastStage ||
                                clamped - lastFraction >= 0.005f ||
                                clamped >= 1f
                            ) {
                                lastFraction = clamped
                                lastStage = text
                                progress = clamped
                                stage = text
                            }
                        }
                    fun levelDat(): ByteArray {
                        val b64 = context.assets.open("level.dat.b64")
                            .use { it.readBytes() }
                            .toString(Charsets.UTF_8)
                        return Base64.decode(b64, Base64.DEFAULT)
                    }
                    when (kind) {
                        Ui2ExportKind.MCWORLD -> {
                            val bytes = MusicExporter.buildMcWorld(
                                current, options, levelDat(),
                                onProgress, checkCancelled,
                            )
                            cacheFile.outputStream().use { it.write(bytes) }
                            require(cacheFile.length() == bytes.size.toLong()) {
                                "导出缓存写入不完整，请重试"
                            }
                            false
                        }
                        Ui2ExportKind.FLAT_ZIP -> {
                            val bytes = MusicExporter.buildFlatWorldZip(
                                current, options, levelDat(),
                                onProgress, checkCancelled,
                            )
                            cacheFile.outputStream().use { it.write(bytes) }
                            require(cacheFile.length() == bytes.size.toLong()) {
                                "导出缓存写入不完整，请重试"
                            }
                            false
                        }
                        Ui2ExportKind.STRUCTURE -> {
                            val bytes = MusicExporter.buildStructure(
                                current, options, onProgress, checkCancelled,
                            )
                            cacheFile.outputStream().use { it.write(bytes) }
                            require(cacheFile.length() == bytes.size.toLong()) {
                                "导出缓存写入不完整，请重试"
                            }
                            false
                        }
                        Ui2ExportKind.INJECT -> {
                            val save = saveFile
                                ?: throw IllegalArgumentException("没有选存档")
                            require(save.isFile && save.canRead()) {
                                "存档不存在或不可读"
                            }
                            require(save.length() in 1..1024L * 1024 * 1024) {
                                "存档大小异常（超过 1GB 或为空）"
                            }
                            require(
                                save.canonicalPath != cacheFile.canonicalPath,
                            ) { "注入输出不能覆盖原存档" }
                            val magic = save.inputStream().use { input ->
                                ByteArray(2).also {
                                    require(input.read(it) == 2) {
                                        "存档文件损坏"
                                    }
                                }
                            }
                            require(
                                magic[0] == 'P'.code.toByte() &&
                                    magic[1] == 'K'.code.toByte(),
                            ) { "选的不是存档 zip 文件" }
                            val result =
                                MusicExporter.injectIntoSaveZipToFile(
                                    save, cacheFile, current, options,
                                    onProgress, checkCancelled,
                                )
                            injectNote = "注入完成：模板 " +
                                result.templateName + "，语法 " +
                                if (result.syntax ==
                                    CommandSyntax.NETEASE
                                ) {
                                    "网易旧语法"
                                } else {
                                    "国际新语法"
                                } + if (result.syntaxDetected) {
                                    "（已探测存档平台）"
                                } else {
                                    "（未能探测，按所选）"
                                } + "；" + result.presetNote +
                                if (result.commandsPatched) {
                                    "；副本已打开命令开关（原存档不动）"
                                } else {
                                    ""
                                } + (result.warning?.let { "；$it" } ?: "")
                            true
                        }
                    }
                }
                require(cacheFile.length() > 0) { "导出文件为空，请重试" }
                currentCoroutineContext().ensureActive()
                progress = 1f
                stage = "生成完成，选择保存位置…"
                lastExport = cacheFile to fileName
                status = injectNote ?: "已生成 $fileName，选择保存位置落盘"
                statusError = false
                onExport(cacheFile, fileName)
            } catch (e: CancellationException) {
                status = "导出已取消"
                statusError = false
            } catch (e: Exception) {
                status = "导出失败：${e.message ?: "未知错误"}"
                statusError = true
            } finally {
                exporting = false
                exportJob = null
            }
        }
        return true
    }

    var consumedSavePick by rememberSaveable { mutableStateOf(0L) }
    LaunchedEffect(savePick?.second) {
        val pick = savePick ?: return@LaunchedEffect
        if (pick.second == consumedSavePick) return@LaunchedEffect
        if (startExport(Ui2ExportKind.INJECT, pick.first)) {
            consumedSavePick = pick.second
        }
    }

    val optionsKey = remember(
        parsed, layout, previewSyntax, soundOverrides, mutedVoices,
        layerEnabled, layerSound, side,
    ) {
        listOf(
            parsed?.fileName, layout, previewSyntax,
            soundOverrides.toString(), mutedVoices.toString(),
            layerEnabled, layerSound, side,
        ).joinToString("|")
    }
    val simOptions = if (parsed != null) optionsFor(side) else null

    Column(Modifier.fillMaxSize().padding(horizontal = 14.dp)) {
        // 顶栏：标题 + 双段胶囊 + 快速导出白圆钮
        Row(
            Modifier.fillMaxWidth().padding(vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(Modifier.weight(1f)) {
                Text("MC 工坊", color = Win.TextMain, fontSize = 22.sp,
                    fontWeight = FontWeight.ExtraBold)
                Text(
                    displayTitle(song),
                    color = Win.TextDim, fontSize = 12.sp, maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            Row(
                Modifier.clip(Ui2.Capsule)
                    .background(Ui2.CardFillSoft)
                    .border(0.5.dp, Ui2.Highlight, Ui2.Capsule)
                    .padding(4.dp),
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Ui2Chip("流水线", tab == 0) { tab = 0 }
                Ui2Chip("导出记录", tab == 1) { tab = 1 }
            }
            Spacer(Modifier.width(10.dp))
            Box(
                Modifier.size(44.dp).clip(CircleShape)
                    .background(
                        if (Win.isDark) Color.White else Color(0xFF101418),
                    )
                    .clickable(enabled = !exporting) {
                        tab = 0
                        expanded = 5
                        startExport(Ui2ExportKind.FLAT_ZIP)
                    },
                contentAlignment = Alignment.Center,
            ) {
                Text("↓", color = Win.OnAccent, fontSize = 20.sp,
                    fontWeight = FontWeight.Bold)
            }
        }

        if (tab == 1) {
            Ui2ExportRecords(
                onGoExport = { tab = 0; expanded = 5 },
            )
            return@Column
        }

        Column(
            Modifier.weight(1f).verticalScroll(rememberScrollState())
                .padding(bottom = 18.dp),
        ) {
            Ui2Steps.forEachIndexed { index, step ->
                val isOpen = expanded == index
                val summary = when (index) {
                    0 -> displayTitle(song)
                    1 -> when (commandStyle) {
                        CommandStyle.FOLLOW -> "跟随格式（自动）"
                        CommandStyle.NETEASE -> "网易旧语法"
                        CommandStyle.INTERNATIONAL -> "国际新语法"
                    }
                    2 -> parsed?.let {
                        "${it.channels.size} 声部" +
                            if (mutedVoices.isNotEmpty()) {
                                " · 静音 ${mutedVoices.size}"
                            } else {
                                ""
                            }
                    } ?: "待解析"
                    3 -> estimate?.let {
                        "${it.blocks} 块 · ${it.sizeX}×${it.sizeY}×${it.sizeZ}"
                    } ?: if (estimating) "估算中…" else "待估算"
                    4 -> estimate?.let { "${it.events} 条命令" } ?: "—"
                    else -> lastExport?.second ?: "四种格式"
                }
                Ui2StepCard(
                    step = step,
                    summary = summary,
                    expanded = isOpen,
                    index = index,
                    onToggle = { expanded = if (isOpen) -1 else index },
                ) {
                    when (index) {
                        0 -> {
                            if (song == null) {
                                Text(
                                    "曲库为空：先导入一首 MIDI 再来工坊。",
                                    color = Color.White.copy(alpha = 0.85f),
                                    fontSize = 13.sp,
                                )
                            } else {
                                Text(
                                    song.subtitle,
                                    color = Color.White.copy(alpha = 0.8f),
                                    fontSize = 12.sp,
                                )
                                parseError?.let {
                                    Spacer(Modifier.height(6.dp))
                                    Text(it, color = Color(0xFFF2A9B8),
                                        fontSize = 12.sp)
                                }
                                if (picked != null && currentSong != null &&
                                    picked.id != currentSong.id
                                ) {
                                    Spacer(Modifier.height(8.dp))
                                    Ui2GhostButton("跟随正在播放") {
                                        pickedId = null
                                    }
                                }
                                Spacer(Modifier.height(10.dp))
                                Column(
                                    Modifier.fillMaxWidth()
                                        .heightIn(max = 220.dp)
                                        .verticalScroll(rememberScrollState()),
                                    verticalArrangement =
                                        Arrangement.spacedBy(6.dp),
                                ) {
                                    for (item in songs) {
                                        val sel = item.id == song.id
                                        Row(
                                            Modifier.fillMaxWidth()
                                                .clip(Ui2.InnerRadius)
                                                .background(
                                                    if (sel) {
                                                        Color.White
                                                    } else {
                                                        Color.Black.copy(
                                                            alpha = 0.35f,
                                                        )
                                                    },
                                                )
                                                .clickable(enabled = !exporting) {
                                                    pickedId = item.id
                                                }
                                                .padding(
                                                    horizontal = 14.dp,
                                                    vertical = 10.dp,
                                                ),
                                            verticalAlignment =
                                                Alignment.CenterVertically,
                                        ) {
                                            Text(
                                                displayTitle(item),
                                                color = if (sel) {
                                                    Color.Black
                                                } else {
                                                    Color.White
                                                },
                                                fontSize = 14.sp,
                                                fontWeight = if (sel) {
                                                    FontWeight.Bold
                                                } else {
                                                    FontWeight.Medium
                                                },
                                                maxLines = 1,
                                                overflow = TextOverflow.Ellipsis,
                                                modifier = Modifier.weight(1f),
                                            )
                                            Text(
                                                item.subtitle,
                                                color = if (sel) {
                                                    Color.Black.copy(
                                                        alpha = 0.6f,
                                                    )
                                                } else {
                                                    Color.White.copy(
                                                        alpha = 0.65f,
                                                    )
                                                },
                                                fontSize = 11.sp,
                                                maxLines = 1,
                                            )
                                        }
                                    }
                                }
                            }
                        }
                        1 -> {
                            Text(
                                "显式选择永远优先，不会被格式强制改写；" +
                                    "不匹配时第一次点导出只警告，再点按所选继续。",
                                color = Color.White.copy(alpha = 0.85f),
                                fontSize = 12.sp,
                            )
                            Spacer(Modifier.height(10.dp))
                            Row(
                                Modifier.horizontalScroll(
                                    rememberScrollState(),
                                ),
                                horizontalArrangement =
                                    Arrangement.spacedBy(8.dp),
                            ) {
                                Ui2Chip(
                                    "跟随格式",
                                    commandStyle == CommandStyle.FOLLOW,
                                ) { setStyle(CommandStyle.FOLLOW) }
                                Ui2Chip(
                                    "网易旧语法",
                                    commandStyle == CommandStyle.NETEASE,
                                ) { setStyle(CommandStyle.NETEASE) }
                                Ui2Chip(
                                    "国际新语法",
                                    commandStyle ==
                                        CommandStyle.INTERNATIONAL,
                                ) { setStyle(CommandStyle.INTERNATIONAL) }
                            }
                            if (samples.isNotEmpty()) {
                                Spacer(Modifier.height(10.dp))
                                Text("命令样例（与导出同源）",
                                    color = Color.White, fontSize = 13.sp,
                                    fontWeight = FontWeight.Bold)
                                for (sample in samples.take(3)) {
                                    Text(
                                        sample,
                                        color = Color.White.copy(alpha = 0.8f),
                                        fontSize = 11.sp, maxLines = 2,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                }
                            }
                        }
                        2 -> {
                            val channels = parsed?.channels ?: emptyList()
                            if (channels.isEmpty()) {
                                Text("解析完成后逐声部调音色/静音。",
                                    color = Color.White.copy(alpha = 0.85f),
                                    fontSize = 13.sp)
                            }
                            for (ch in channels) {
                                val muted = ch.channel in mutedVoices
                                val sound = soundOverrides[ch.channel]
                                    ?: ch.defaultSound
                                Row(
                                    Modifier.fillMaxWidth()
                                        .padding(vertical = 5.dp),
                                    verticalAlignment =
                                        Alignment.CenterVertically,
                                ) {
                                    Column(Modifier.weight(1f)) {
                                        Text(
                                            "通道 ${ch.channel + 1} · " +
                                                if (ch.isDrums) {
                                                    "鼓组"
                                                } else {
                                                    "音色 ${sound.label}"
                                                },
                                            color = Color.White,
                                            fontSize = 13.sp,
                                            fontWeight = FontWeight.SemiBold,
                                        )
                                        Text(
                                            "${ch.noteCount} 音符",
                                            color = Color.White.copy(
                                                alpha = 0.7f,
                                            ),
                                            fontSize = 11.sp,
                                        )
                                    }
                                    if (!ch.isDrums) {
                                        Row(
                                            Modifier.horizontalScroll(
                                                rememberScrollState(),
                                            ),
                                            horizontalArrangement =
                                                Arrangement.spacedBy(6.dp),
                                        ) {
                                            for (s in Sound.entries) {
                                                if (s == Sound.DRUMS) continue
                                                Ui2Chip(s.label, sound == s) {
                                                    soundOverrides =
                                                        soundOverrides +
                                                            (ch.channel to s)
                                                }
                                            }
                                        }
                                        Spacer(Modifier.width(8.dp))
                                    }
                                    Ui2Chip(if (muted) "已静音" else "静音", muted) {
                                        mutedVoices = if (muted) {
                                            mutedVoices - ch.channel
                                        } else {
                                            mutedVoices + ch.channel
                                        }
                                    }
                                }
                            }
                            Spacer(Modifier.height(8.dp))
                            Ui2SwitchRow(
                                "多音色叠加",
                                "非鼓音符额外叠一层音色（块数约翻倍）",
                                layerEnabled,
                            ) { layerEnabled = it }
                            if (layerEnabled) {
                                Row(
                                    Modifier.horizontalScroll(
                                        rememberScrollState(),
                                    ),
                                    horizontalArrangement =
                                        Arrangement.spacedBy(8.dp),
                                ) {
                                    for (s in Sound.entries) {
                                        if (s == Sound.DRUMS) continue
                                        Ui2Chip("叠${s.label}", layerSound == s) {
                                            layerSoundName = s.name
                                        }
                                    }
                                }
                            }
                            Ui2SwitchRow(
                                "带入混音台",
                                "静音/独奏/音量/移调随导出（默认关防无声）",
                                applyMixer,
                            ) { applyMixer = it }
                        }
                        3 -> {
                            Row(
                                horizontalArrangement =
                                    Arrangement.spacedBy(8.dp),
                            ) {
                                Ui2Chip(
                                    "螺旋 spiral",
                                    layout == LayoutKind.SPIRAL,
                                ) { layoutName = LayoutKind.SPIRAL.name }
                                Ui2Chip(
                                    "密集 dense",
                                    layout == LayoutKind.DENSE,
                                ) { layoutName = LayoutKind.DENSE.name }
                            }
                            Spacer(Modifier.height(12.dp))
                            val est = estimate
                            if (est == null) {
                                Text(
                                    if (estimating) {
                                        "估算中…"
                                    } else {
                                        "选曲解析后自动估算占地"
                                    },
                                    color = Color.White.copy(alpha = 0.85f),
                                    fontSize = 13.sp,
                                )
                            } else {
                                Row(
                                    Modifier.fillMaxWidth(),
                                    horizontalArrangement =
                                        Arrangement.SpaceBetween,
                                ) {
                                    Ui2Stat("命令块", "${est.blocks}")
                                    Ui2Stat(
                                        "占地",
                                        "${est.sizeX}×${est.sizeY}×${est.sizeZ}",
                                    )
                                    Ui2Stat("命令", "${est.events}")
                                    Ui2Stat("边长", "$side")
                                }
                                if (est.blocks > 150_000) {
                                    Spacer(Modifier.height(8.dp))
                                    Text(
                                        "超过 150k 块上限，导出会被拦截：" +
                                            "关叠加或静音声部",
                                        color = Color(0xFFF2A9B8),
                                        fontSize = 12.sp,
                                        fontWeight = FontWeight.Bold,
                                    )
                                }
                                if (density.isNotEmpty()) {
                                    Spacer(Modifier.height(12.dp))
                                    Text("音符密度（全曲）",
                                        color = Color.White, fontSize = 12.sp,
                                        fontWeight = FontWeight.Bold)
                                    Canvas(
                                        Modifier.fillMaxWidth().height(54.dp),
                                    ) {
                                        val maxV = density.max()
                                            .coerceAtLeast(0.001f)
                                        val bw = size.width / density.size
                                        density.forEachIndexed { i, v ->
                                            val h = (v / maxV) * size.height
                                            drawRoundRect(
                                                color = Color.White.copy(
                                                    alpha = 0.85f,
                                                ),
                                                topLeft = Offset(
                                                    i * bw + 1f,
                                                    size.height - h,
                                                ),
                                                size = Size(
                                                    (bw - 2f).coerceAtLeast(1f),
                                                    h,
                                                ),
                                                cornerRadius =
                                                    androidx.compose.ui.geometry
                                                        .CornerRadius(3f, 3f),
                                            )
                                        }
                                    }
                                }
                            }
                            Spacer(Modifier.height(8.dp))
                            Ui2SwitchRow(
                                "背包预置方块",
                                "导出时把隐藏方块放进玩家背包",
                                presetEnabled,
                            ) { presetEnabled = it }
                            if (presetEnabled) {
                                Row(
                                    Modifier.horizontalScroll(
                                        rememberScrollState(),
                                    ),
                                    horizontalArrangement =
                                        Arrangement.spacedBy(8.dp),
                                ) {
                                    for ((id, label) in HIDDEN_BLOCK_PRESETS) {
                                        Ui2Chip(label, presetBlockId == id) {
                                            presetBlockId = id
                                        }
                                    }
                                }
                                Ui2SliderRow(
                                    "背包格位", "$presetSlot",
                                    presetSlot.toFloat(), 0f..35f,
                                ) { presetSlot = it.toInt() }
                                Ui2SliderRow(
                                    "数量", "$presetCount",
                                    presetCount.toFloat(), 1f..64f,
                                ) { presetCount = it.toInt() }
                            }
                        }
                        4 -> {
                            Text(
                                "预览与导出同一命令链逐块对应，" +
                                    "渲染只画表面块，数字不变。",
                                color = Color.White.copy(alpha = 0.85f),
                                fontSize = 12.sp,
                            )
                            Spacer(Modifier.height(10.dp))
                            Box(
                                Modifier.fillMaxWidth()
                                    .clip(Ui2.InnerRadius)
                                    .background(Ui2.CardFill)
                                    .padding(8.dp),
                            ) {
                                Column {
                                    McSimulatorModule(
                                        parsed = parsed,
                                        options = simOptions,
                                        optionsKey = optionsKey,
                                        enterIndex = 4,
                                    )
                                    Spacer(Modifier.height(10.dp))
                                    McSimulator3DModule(
                                        parsed = parsed,
                                        options = simOptions,
                                        optionsKey = optionsKey,
                                        enterIndex = 5,
                                    )
                                }
                            }
                        }
                        else -> {
                            for (kind in Ui2ExportKind.entries) {
                                Row(
                                    Modifier.fillMaxWidth()
                                        .padding(vertical = 5.dp)
                                        .clip(Ui2.InnerRadius)
                                        .background(
                                            Color.Black.copy(alpha = 0.35f),
                                        )
                                        .border(
                                            0.5.dp, Ui2.Highlight,
                                            Ui2.InnerRadius,
                                        )
                                        .clickable(enabled = !exporting) {
                                            if (kind == Ui2ExportKind.INJECT) {
                                                // 先走警告确认再选文件：
                                                // 无存档时 startExport
                                                // 会因缺文件报错，故注入
                                                // 先选文件、回来自动导
                                                // （警告在 startExport 内）
                                                onPickSave()
                                            } else {
                                                startExport(kind)
                                            }
                                        }
                                        .padding(
                                            horizontal = 14.dp,
                                            vertical = 12.dp,
                                        ),
                                    verticalAlignment =
                                        Alignment.CenterVertically,
                                ) {
                                    Column(Modifier.weight(1f)) {
                                        Text(kind.label, color = Color.White,
                                            fontSize = 14.sp,
                                            fontWeight = FontWeight.Bold)
                                        Text(kind.desc,
                                            color = Color.White.copy(
                                                alpha = 0.75f,
                                            ),
                                            fontSize = 12.sp)
                                    }
                                    Text("›", color = Color.White,
                                        fontSize = 20.sp,
                                        fontWeight = FontWeight.Bold)
                                }
                            }
                            if (exporting) {
                                Spacer(Modifier.height(12.dp))
                                val animated by animateFloatAsState(
                                    progress, tween(200), label = "wsProg",
                                )
                                LinearProgressIndicator(
                                    progress = { animated },
                                    modifier = Modifier.fillMaxWidth()
                                        .height(6.dp)
                                        .clip(Ui2.Capsule),
                                    color = Color.White,
                                    trackColor = Color.Black.copy(alpha = 0.4f),
                                )
                                Spacer(Modifier.height(6.dp))
                                Row(
                                    verticalAlignment =
                                        Alignment.CenterVertically,
                                ) {
                                    Text(
                                        stage,
                                        color = Color.White.copy(alpha = 0.9f),
                                        fontSize = 12.sp,
                                        modifier = Modifier.weight(1f),
                                    )
                                    Ui2GhostButton("取消导出") {
                                        exportJob?.cancel()
                                    }
                                }
                            }
                            lastExport?.let { (file, name) ->
                                Spacer(Modifier.height(10.dp))
                                Ui2PrimaryButton(
                                    "再次保存 $name",
                                    Modifier.fillMaxWidth(),
                                    enabled = !exporting,
                                ) { onExport(file, name) }
                            }
                        }
                    }
                }
                // 层叠：未展开卡只露头，负间距叠压
                if (!isOpen && index < Ui2Steps.lastIndex) {
                    Spacer(Modifier.height(2.dp))
                } else {
                    Spacer(Modifier.height(12.dp))
                }
            }
            status?.let {
                Ui2StatusLine(it, statusError)
                Spacer(Modifier.height(10.dp))
            }
        }
    }
}

@Composable
private fun Ui2Stat(label: String, value: String) {
    Column(horizontalAlignment = Alignment.CenterHorizontally) {
        Text(value, color = Color.White, fontSize = 17.sp,
            fontWeight = FontWeight.ExtraBold, maxLines = 1)
        Text(label, color = Color.White.copy(alpha = 0.75f),
            fontSize = 11.sp)
    }
}

/** 层叠步骤卡：彩色渐变+54%压暗保白字对比，展开动画。 */
@Composable
private fun Ui2StepCard(
    step: Ui2Step,
    summary: String,
    expanded: Boolean,
    index: Int,
    onToggle: () -> Unit,
    content: @Composable () -> Unit,
) {
    val lift by animateFloatAsState(
        if (expanded) 1f else 0.985f, tween(260), label = "stepLift",
    )
    Box(
        Modifier.fillMaxWidth()
            .ui2Enter(index)
            .graphicsLayer { scaleX = lift; scaleY = lift }
            .clip(Ui2.CardRadius)
            .background(
                Brush.linearGradient(
                    listOf(
                        step.color,
                        step.color.copy(alpha = 0.72f),
                    ),
                ),
            )
            .border(0.5.dp, Ui2.Highlight, Ui2.CardRadius),
    ) {
        // 压暗罩只压背景不压内容：先画罩再画内容列
        Box(Modifier.matchParentSize().background(Ui2.Scrim))
        Column(Modifier.padding(horizontal = 18.dp, vertical = 14.dp)) {
            Row(
                Modifier.fillMaxWidth().clickable { onToggle() },
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(step.number, color = Color.White.copy(alpha = 0.75f),
                    fontSize = 13.sp, fontWeight = FontWeight.Bold)
                Spacer(Modifier.width(10.dp))
                Text(step.title, color = Color.White, fontSize = 18.sp,
                    fontWeight = FontWeight.ExtraBold, maxLines = 1)
                Spacer(Modifier.width(10.dp))
                Text(
                    summary,
                    color = Color.White.copy(alpha = 0.8f),
                    fontSize = 12.sp, maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                Text(
                    if (expanded) "⌃" else "⌄",
                    color = Color.White, fontSize = 18.sp,
                    fontWeight = FontWeight.Bold,
                )
            }
            Ui2Expand(expanded) {
                Spacer(Modifier.height(12.dp))
                content()
            }
        }
    }
}

@Composable
private fun Ui2ExportRecords(onGoExport: () -> Unit) {
    val context = LocalContext.current
    var tick by remember { mutableIntStateOf(0) }
    val records = remember(tick) { ExportHistoryStore.load(context) }
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState())
            .padding(bottom = 18.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        if (records.isEmpty()) {
            Ui2Card(Modifier.fillMaxWidth()) {
                Text("还没有导出记录", color = Win.TextMain,
                    fontSize = 16.sp, fontWeight = FontWeight.Bold)
                Spacer(Modifier.height(6.dp))
                Text("保存成功后才记账，取消保存不留假记录。",
                    color = Win.TextDim, fontSize = 13.sp)
                Spacer(Modifier.height(12.dp))
                Ui2PrimaryButton("去导出") { onGoExport() }
            }
        } else {
            for ((i, record) in records.withIndex()) {
                Ui2Card(Modifier.fillMaxWidth().ui2Enter(i)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text(record.fileName, color = Win.TextMain,
                                fontSize = 14.sp,
                                fontWeight = FontWeight.SemiBold,
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis)
                            Text(record.kind, color = Win.TextDim,
                                fontSize = 12.sp)
                        }
                        Text(
                            java.text.SimpleDateFormat(
                                "MM-dd HH:mm",
                                java.util.Locale.getDefault(),
                            ).format(java.util.Date(record.timeMs)),
                            color = Win.TextDim, fontSize = 12.sp,
                        )
                    }
                }
            }
            Ui2GhostButton("清空记录", danger = true) {
                ExportHistoryStore.clear(context)
                tick++
            }
        }
    }
}
