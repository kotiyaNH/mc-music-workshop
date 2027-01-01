package ci.kz.kotiya.midiplayer.ui2

import android.content.ClipData
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.EnterTransition
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.util.Base64
import androidx.compose.animation.core.animateFloatAsState
import androidx.core.content.FileProvider
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.togetherWith
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.itemsIndexed as gridItemsIndexed
import androidx.compose.foundation.lazy.items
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
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import ci.kz.kotiya.midiplayer.ExportHistoryStore
import ci.kz.kotiya.midiplayer.ParsedMidi
import ci.kz.kotiya.midiplayer.McSimulator3DModule
import ci.kz.kotiya.midiplayer.McSimulatorModule
import ci.kz.kotiya.midiplayer.Song
import ci.kz.kotiya.midiplayer.Ui2AccentStore
import ci.kz.kotiya.midiplayer.Win
import ci.kz.kotiya.midiplayer.ui2.shell.ShellTokens
import ci.kz.kotiya.midiplayer.WorkshopPrefs
import ci.kz.kotiya.midiplayer.core2.CoreLibrary
import ci.kz.kotiya.midiplayer.core2.CorePlayer
import androidx.compose.runtime.collectAsState
import ci.kz.kotiya.midiplayer.libraryDisplayNames
import ci.kz.kotiya.midiplayer.loadLibraryAliases
import ci.kz.kotiya.midiplayer.workshop.ChannelInfo
import ci.kz.kotiya.midiplayer.workshop.CommandStyle
import ci.kz.kotiya.midiplayer.workshop.CommandSyntax
import ci.kz.kotiya.midiplayer.workshop.Estimate
import ci.kz.kotiya.midiplayer.workshop.ExportOptions
import ci.kz.kotiya.midiplayer.workshop.HIDDEN_BLOCK_PRESETS
import ci.kz.kotiya.midiplayer.workshop.InventoryPreset
import ci.kz.kotiya.midiplayer.workshop.LayoutKind
import ci.kz.kotiya.midiplayer.workshop.MidiEngine
import ci.kz.kotiya.midiplayer.core2.CoreEvent
import ci.kz.kotiya.midiplayer.core2.CoreMidi
import ci.kz.kotiya.midiplayer.core2.CoreMidiParseException
import ci.kz.kotiya.midiplayer.workshop.MidiSong
import ci.kz.kotiya.midiplayer.workshop.NoteEvent
import ci.kz.kotiya.midiplayer.workshop.McArchiveImport
import ci.kz.kotiya.midiplayer.workshop.McPlaysoundScan
import ci.kz.kotiya.midiplayer.workshop.MusicExporter
import ci.kz.kotiya.midiplayer.workshop.SaveEncryption
import ci.kz.kotiya.midiplayer.workshop.Sound
import java.io.File
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.withContext
import kotlin.math.PI
import kotlin.math.exp
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlinx.collections.immutable.persistentListOf
import ui.feice.mochi.basic.MochiBadge
import ui.feice.mochi.basic.MochiButton
import ui.feice.mochi.basic.MochiButtonColors
import ui.feice.mochi.basic.MochiButtonStyle
import ui.feice.mochi.basic.MochiConfirmationDialog
import ui.feice.mochi.basic.MochiDialog
import ui.feice.mochi.basic.MochiDialogAction
import ui.feice.mochi.basic.MochiDialogActionRole
import ui.feice.mochi.basic.MochiIconButton
import ui.feice.mochi.basic.MochiSelectFrame
import ui.feice.mochi.basic.MochiSelectionCheck
import ui.feice.mochi.basic.MochiSurface
import ui.feice.mochi.basic.MochiSearchBar
import ui.feice.mochi.basic.MochiTextField
import ui.feice.mochi.basic.MochiTextFieldDefaults
import ui.feice.mochi.basic.MochiWavyProgressBar

/**
 * UI2 MC 工坊（安卓全重建路3）：Wallet 层叠彩色步骤卡。
 * 逻辑口径与 iOS/旧版一致：语法三档不强制（显式选择永远
 * 优先，不匹配第一次警告、再点按所选继续）、布局 150k
 * 块拦截、预览与导出同源（同一 ExportOptions 喂估算/
 * 模拟器/导出）、导出真回执（落缓存校验后才交保存框，
 * 记录由主界面保存成功后统一写）。
 */

private enum class Ui2ExportKind(val label: String, val desc: String) {
    FLAT_ZIP("网易版世界 zip", "导入存档按按钮即播"),
    MCWORLD("国际版 .mcworld", "国际基岩世界"),
    STRUCTURE(
        "结构 .mcstructure",
        "结构方块加载进已有存档",
    ),
    INJECT("注入存档副本", "原存档不动"),
    FUNCTION_PACK("函数行为包 .mcpack", "当前曲目直导，进世界 /function 播放"),
    INJECT_FUNCTION("选存档注入函数", "函数直接注入存档副本"),
    // 06 多选：多首歌一次批量注入同一存档副本
    BATCH_INJECT_FUNCTION(
        "批量函数注入存档",
        "01 勾多首一次注入同一存档副本",
    ),
}

/**
 * 导出/注入单一来源（推倒重做）：全屏只认一个当前来源，
 * 自定义名/预览/主按钮/回执全绑它，非当前来源不混排。
 * SONG=工坊所选歌；ARCHIVE=存档已有音乐（扫描转换）。
 */

/** 函数文件 stem 归一：base_tick/_sched/_stop/_b3 都算 base。 */
private fun ui2FunctionBaseName(stem: String): String =
    stem.removeSuffix("_tick").removeSuffix("_sched")
        .removeSuffix("_stop")
        .replace(Regex("_b\\d+$"), "")

// 存档已有函数分两堆：外来函数名（重名校验用）
// 与工坊自有旧包函数名（mcw_<本族>，上次注入的
// 自己，重复注入替换更新不算重名，弹窗明示）。
// 路径形如 .../behavior_packs/<包>/functions/<stem>.mcfunction，
// 根 functions/ 无包名按外来算。
private fun ui2PackAndStem(path: String): Pair<String, String>? {
    if (!path.endsWith(".mcfunction")) return null
    val stem = path.substringAfterLast('/')
        .removeSuffix(".mcfunction")
    // 世界根在 zip 根时路径是 behavior_packs/<包>/...
    // 无前导斜杠，旧判定只认 /behavior_packs/ 会把
    // 自有包判外来；两种形态都认。
    val marker = "behavior_packs/"
    val at = when {
        path.startsWith(marker) -> 0
        else -> path.indexOf("/" + marker).let {
            if (it >= 0) it + 1 else -1
        }
    }
    if (at >= 0) {
        val parts = path.substring(at + marker.length)
            .split("/")
        if (parts.size == 3 && parts[1] == "functions") {
            return parts[0] to stem
        }
        return null
    }
    if (path.startsWith("functions/") ||
        path.contains("/functions/")
    ) {
        return "" to stem
    }
    return null
}

private fun ui2SplitExistingFunctions(
    packStems: Sequence<Pair<String, String>>,
): Pair<Set<String>, Set<String>> {
    val foreign = mutableSetOf<String>()
    val own = mutableSetOf<String>()
    for ((pack, stem) in packStems) {
        val target = if (
            McPlaysoundScan.isOwnWorkshopPackStem(pack, stem)
        ) {
            own
        } else {
            foreign
        }
        target.add(stem)
        target.add(ui2FunctionBaseName(stem))
        // 默认名带内容哈希：净化名也算已有，重复
        // 注入弹窗靠它认出旧包（合并包每首同理）。
        target.add(
            McPlaysoundScan.sanitizedStem(
                ui2FunctionBaseName(stem),
            ),
        )
    }
    return foreign to own
}

// 存档目录里已有外来函数名（自有旧包不算重名）。
private fun ui2ExistingFunctionNames(dir: File?): Set<String> {
    if (dir == null || !dir.isDirectory) return emptySet()
    return runCatching {
        ui2SplitExistingFunctions(
            dir.walkTopDown()
                .filter { it.isFile }
                .mapNotNull {
                    ui2PackAndStem(
                        it.path.replace('\\', '/'),
                    )
                },
        ).first
    }.getOrDefault(emptySet())
}

/**
 * 选中的存档压缩包里已有函数（只列条目名不解压）：
 * first=外来函数名（重名校验），second=自有旧包
 * 函数名（重复注入将替换，弹窗明示）。
 */
private fun ui2ExistingFunctionsInZip(
    file: File?,
): Pair<Set<String>, Set<String>> {
    if (file == null || !file.isFile) {
        return emptySet<String>() to emptySet()
    }
    return runCatching {
        java.util.zip.ZipFile(file).use { zip ->
            ui2SplitExistingFunctions(
                zip.entries().asSequence()
                    .mapNotNull {
                        ui2PackAndStem(
                            it.name.replace('\\', '/'),
                        )
                    },
            )
        }
    }.getOrDefault(emptySet<String>() to emptySet())
}

private enum class Ui2SourceKind { SONG, ARCHIVE }

/** 生成回执：绑来源键，切走不显示、切回还在，不挂错来源。 */
private data class Ui2Receipt(
    val sourceKey: String,
    val title: String,
    val fileName: String,
    val playCommand: String?,
    val detail: String,
    val sourceLabel: String = "",
    val durationText: String? = null,
    val sizeText: String? = null,
    // 卡片措辞不混称：注入类「注入完成，已导出副本」，
    // 纯导出「导出完成，未注入存档」。
    val headline: String = "导出完成，未注入存档",
    val method: String = "",
    val inGame: String = "",
    val exportedWhat: String = "",
    val injectedWhat: String = "未注入任何存档",
    /** 实际导出形式（注入/行为包/世界 zip/结构/mcworld）。 */
    val form: String = "未记录",
    /** 塔 XYZ + 占地范围；无塔如实写无塔。 */
    val location: String = "未记录",
    /** 进来/出去加密状态 + 是否实际加密/解密/跟随。 */
    val encryption: String = "未记录",
    /** 生成形式键 + 参数指纹：参数改后完成卡标过期。 */
    val kind: String = "",
    val fingerprint: String = "",
) {
    fun recordDetail(): String =
        "形式：$form；位置：$location；加解密：$encryption"
}

/** 完成卡参数指纹：只含真正影响该形式产物的字段。
 * side 是估算派生值不进指纹（布局/静音已在内，
 * side 变化必有源头字段变化，防估算未刷新假过期）。 */
private fun ui2ReceiptFingerprint(
    kind: Ui2ExportKind,
    songId: String,
    options: ExportOptions,
    customCommand: String?,
    encryptionExplicit: Boolean,
): String {
    val parts = mutableListOf(
        kind.name, songId, options.title,
        options.syntax.name,
        options.mutedChannels.sorted().joinToString(","),
        options.soundOverrides.entries.sortedBy { it.key }
            .joinToString(",") { "${it.key}:${it.value.name}" },
        options.channelVolumes.entries.sortedBy { it.key }
            .joinToString(",") { "${it.key}:${it.value}" },
        options.transpose.toString(),
        if (options.layerEnabled) {
            options.layerSound.name
        } else {
            "-"
        },
    )
    when (kind) {
        Ui2ExportKind.FUNCTION_PACK -> parts += listOf(
            customCommand.orEmpty(),
            options.bucketLineCap.toString(),
        )
        Ui2ExportKind.INJECT_FUNCTION -> parts += listOf(
            customCommand.orEmpty(),
            options.bucketLineCap.toString(),
            options.saveEncryption.name,
            encryptionExplicit.toString(),
            options.syntaxAutoDetect.toString(),
        )
        Ui2ExportKind.STRUCTURE -> parts += listOf(
            options.structureName, options.layout.name,
        )
        Ui2ExportKind.FLAT_ZIP, Ui2ExportKind.MCWORLD,
        Ui2ExportKind.INJECT -> {
            val preset = options.inventoryPreset
            parts += listOf(
                options.layout.name,
                if (options.towerOriginCustom) {
                    "${options.towerX},${options.towerY}," +
                        options.towerZ
                } else {
                    "spawn"
                },
                if (preset.enabled) {
                    "${preset.blockId}|${preset.slot}|" +
                        "${preset.count}|${preset.structureName}"
                } else {
                    "-"
                },
                options.saveEncryption.name,
            )
            if (kind == Ui2ExportKind.INJECT) {
                parts += listOf(
                    encryptionExplicit.toString(),
                    options.syntaxAutoDetect.toString(),
                )
            }
        }
        Ui2ExportKind.BATCH_INJECT_FUNCTION -> Unit
    }
    return parts.joinToString("\u001f")
}

private fun ui2BatchFingerprint(
    kind: Ui2ExportKind,
    entries: List<String>,
    shared: ExportOptions,
    encryptionExplicit: Boolean,
): String {
    val parts = mutableListOf(kind.name, shared.syntax.name)
    if (kind == Ui2ExportKind.BATCH_INJECT_FUNCTION) {
        parts += listOf(
            shared.bucketLineCap.toString(),
            shared.saveEncryption.name,
            encryptionExplicit.toString(),
            shared.syntaxAutoDetect.toString(),
        )
    } else {
        parts += listOf(shared.structureName, shared.layout.name)
    }
    parts += entries
    return parts.joinToString("\u001f")
}

private fun ui2ArchiveFingerprint(
    inject: Boolean,
    entryPath: String,
    outputName: String,
    customCommand: String?,
    syntax: CommandSyntax,
    syntaxAutoDetect: Boolean,
    bucketLineCap: Int,
    scanned: McPlaysoundScan.ScanResult,
    withBeatTableZip: Boolean = false,
): String = listOf(
    if (inject) "archive-inject" else "archive-pack",
    entryPath, outputName, customCommand.orEmpty(),
    syntax.name, syntaxAutoDetect.toString(),
    bucketLineCap.toString(),
    scanned.playsoundCount.toString(),
    scanned.sequenceCount.toString(),
    scanned.durationTicks.toString(),
    // 内容哈希：重扫计数全同但事件变了也标过期
    scanned.eventsHash.toString(),
    withBeatTableZip.toString(),
    // 行为包不含存档 db，加解密不影响包；注入才比。
    if (inject) scanned.encryptionState.name else "-",
).joinToString("\u001f")

private fun ui2DurationText(seconds: Double): String {
    if (!seconds.isFinite() || seconds <= 0) return "—"
    val total = seconds.roundToInt()
    return "%d:%02d".format(total / 60, total % 60)
}

private data class Ui2Step(
    val number: String,
    val title: String,
    /** 深色暖黑卡底（保持）。 */
    val color: Color,
    /** 浅色浅暖卡底（F3EDE3 系微差，不做彩虹卡）。 */
    val lightColor: Color,
)

// 步骤卡 7 色原为彼此难分（深卡差 <1.2:1、浅卡
// 微差），统一一色：靠编号/标题/橙环分步，不靠色差。
private val Ui2Steps = listOf(
    Ui2Step("01", "选曲", Color(0xFF4A3226), Color(0xFFF3EDE3)),
    Ui2Step("02", "命令语法", Color(0xFF4A3226), Color(0xFFF3EDE3)),
    Ui2Step("03", "声部", Color(0xFF4A3226), Color(0xFFF3EDE3)),
    Ui2Step("04", "布局占地", Color(0xFF4A3226), Color(0xFFF3EDE3)),
    Ui2Step("05", "模拟器预览", Color(0xFF4A3226), Color(0xFFF3EDE3)),
    Ui2Step("06", "函数注入", Color(0xFF4A3226), Color(0xFFF3EDE3)),
    Ui2Step("07", "导出", Color(0xFF4A3226), Color(0xFFF3EDE3)),
)

/**
 * 开局方式：流水线开局先弹卡选方式，选后只显
 * 该方式卡片组（堆叠形式保留），状态隔离、
 * 切换不串。每种方式对应各自卡片组。
 */
private enum class Ui2PipelineMethod(
    val title: String,
    val detail: String,
    val steps: List<Int>,
    /** 方式卡彩虹色（恢复）：深色调保白字 AA。 */
    val cardColor: Color,
) {
    FUNCTION_SINGLE(
        "单首函数注入",
        "勾 1 首或选一首，注入存档副本，/function 播放",
        listOf(0, 1, 2, 5),
        Color(0xFFB3261E),
    ),
    FUNCTION_MULTI(
        "多首批量函数注入",
        "01 勾多首，一次批量注入同一存档副本",
        listOf(0, 1, 5),
        Color(0xFF9A4A12),
    ),
    FUNCTION_PACK(
        "函数行为包",
        "只导出 .mcpack 文件，不注入存档",
        listOf(0, 1, 2, 5),
        Color(0xFF7A5A00),
    ),
    TOWER_INJECT(
        "塔注入存档",
        "命令方块塔注入已有存档副本，勾多首批量注入",
        listOf(0, 1, 2, 3, 4, 6),
        Color(0xFF1E6B34),
    ),
    WORLD(
        "世界包导出",
        "新建世界，塔已预生成；网易 zip 与国际 .mcworld 都可选，不按语法过滤",
        listOf(0, 1, 2, 3, 4, 6),
        Color(0xFF175E8C),
    ),
    STRUCTURE(
        "结构导出",
        ".mcstructure，勾多首自动批量打包",
        listOf(0, 1, 2, 3, 4, 6),
        Color(0xFF3D4FA3),
    ),
    ARCHIVE_MUSIC(
        "存档已有音乐",
        "识别存档已有音乐，转换注入副本",
        listOf(0, 1, 5),
        Color(0xFF6B3FA0),
    ),
}

/**
 * 工坊步骤卡内墨色双态：深色暖黑卡白字、浅色浅暖卡
 * 深字 2D2520。卡内一切正文/次级/输入框/未选内层底
 * 走这里，不再硬编码白字黑底（浅色会白字压浅卡）。
 * 语义色（方块/音色/导出格式色带）不走这里。
 */
private val WsInk: Color
    get() = Ui2AccentStore.monoOr(
        if (Win.isDark) Color.White else Color(0xFF2D2520),
        Win.TextMain,
    )

// AA 地板（同 iOS onCard）：alpha≥0.5 是文字/图标
// 意图，浅卡 0.65 小字压卡面仅 4.5:1、压内层底
// E9DFD0 仅 4.26:1，地板抬 0.72（约 5.2:1 起）；
// alpha<0.5 是填充/辉光/禁用意图，不动。
private fun wsInk(alpha: Float): Color =
    WsInk.copy(alpha = if (alpha >= 0.5f) {
        maxOf(alpha, 0.72f)
    } else {
        alpha
    })

/** 卡内未选内层底：深色黑罩、浅色深一档浅暖实色。 */
private val WsInnerFill: Color
    get() = Ui2AccentStore.monoOr(
        if (Win.isDark) {
            Color.Black.copy(alpha = 0.35f)
        } else {
            Color(0xFFE9DFD0)
        },
        if (Win.isDark) {
            Color.Black.copy(alpha = 0.35f)
        } else {
            Ui2AccentStore.monoCardStrong(dark = false)
        },
    )

/** 卡内选中底/字：双态黑底白字，与全站选中一致
 * （深色旧白底黑字与全站反着）。黑底压深卡与未选
 * 内层底差小，选中面另带橙环/勾补差。 */
private val WsSelectedFill: Color
    get() = Ui2AccentStore.monoOr(
        if (Win.isDark) Color.Black else Color(0xFF2D2520),
        if (Win.isDark) Color.Black else Color(0xFF1C1C1E),
    )
private val WsOnSelected: Color
    get() = Color.White

/** 挑选卡（方块/布局/音色/语法）选中底：与未选内层
 * 底的填充差须 ≥1.6:1。深色白罩 0.30（压深卡+压暗
 * 罩后对未选约 2.9:1，白字约 6.8:1）；浅色旧橙罩
 * 0.20 对未选仅约 1.1:1，改深橙 B44A24 0.55
 * （对未选约 1.9:1，深字约 5.9:1）。 */
private val WsPickSelectedFill: Color
    get() = Ui2AccentStore.monoOr(
        if (Win.isDark) {
            Color.White.copy(alpha = 0.30f)
        } else {
            Color(0xFFB44A24).copy(alpha = 0.55f)
        },
        // mono 浅选中灰罩：压内层 E0E0E0 后对未选
        // 约 1.9:1、深字约 7:1（同橙罩档差）
        if (Win.isDark) {
            Color.White.copy(alpha = 0.30f)
        } else {
            Color(0xFF595959).copy(alpha = 0.45f)
        },
    )

/** 工坊 prefs 类型化安全读：键被旧版/损坏数据存成
 * 别类型时裸读抛 ClassCast 进面板首帧闪退，
 * runCatching 回退默认值。 */
private fun SharedPreferences.wsString(
    key: String,
    default: String?,
): String? = runCatching { getString(key, default) }
    .getOrDefault(default)

private fun SharedPreferences.wsInt(
    key: String,
    default: Int,
): Int = runCatching { getInt(key, default) }
    .getOrDefault(default)

private fun SharedPreferences.wsBoolean(
    key: String,
    default: Boolean,
): Boolean = runCatching { getBoolean(key, default) }
    .getOrDefault(default)

/** 重活失败文案：OOM 明示内存不足已降级，不报未知错误。 */
private fun wsFailureText(e: Throwable): String =
    if (e is OutOfMemoryError) {
        "内存不足，已降级停掉这一步（播放不受影响），" +
            "换一首音符少的歌或关掉叠加再试"
    } else {
        e.message ?: "未知错误"
    }

/** 卡内输入框底：深色白罩、浅色近白实色。 */
private val WsFieldFill: Color
    get() = Ui2AccentStore.monoOr(
        if (Win.isDark) {
            Color.White.copy(alpha = 0.14f)
        } else {
            Color(0xFFFFFCF7).copy(alpha = 0.78f)
        },
        if (Win.isDark) {
            Color.White.copy(alpha = 0.14f)
        } else {
            Color.White.copy(alpha = 0.78f)
        },
    )

/** 卡内警告/危险字：浅色压深保对比，深色保持亮色。 */
private val WsWarn: Color
    get() = if (Win.isDark) Color(0xFFFFD166) else Color(0xFF7A5E14)
private val WsDanger: Color
    get() = if (Win.isDark) Color(0xFFF2A9B8) else Color(0xFF96455A)

/** 橙色当字色双态：D97757 小字浅卡仅 2.3:1、深卡 3.9:1
 * 双挂 AA；浅压 9E4020（陶土橙套装 accentLight，
 * 压内层底 E9DFD0 4.96:1，旧 B44A24 仅 4.03:1）、
 * 深提 F0A583（6+:1）。橙作底/描边仍用
 * DuetTokens.Orange。 */
private val WsOrangeText: Color
    get() = Ui2AccentStore.monoOr(
        if (Win.isDark) {
            Color(0xFFF0A583)
        } else {
            Color(0xFF9E4020)
        },
        Win.Accent,
    )

/** 工坊解析结果：[warning] 非空 = 部分解析（截断/丢音），界面必须明示。 */
internal data class Ui2WsParsed(val song: MidiSong, val warning: String?)

/**
 * 工坊选曲解析切 core2 [CoreMidi]（与播放同口径）：format 2、
 * meta/SysEx 后 running status、单轨损坏只截该轨等能播的
 * 文件不再被旧 MidiEngine 严格口径误报损坏。core2 结果再
 * 适配成导出/模拟器共用的 [MidiSong]（音色/音量/游戏刻
 * 口径不变，program 取音符时刻的乐器）。
 *
 * 截断/超限不假装完整：文件超 64MB、音符超 100 万、事件
 * 超 200 万、轨道超 1024 直接报上限拒绝；轨道 chunk 声明
 * 长度越过文件尾（尾部截断）时钳制该 chunk 长度挽救已
 * 完整部分并明示已解析音符数；声明轨道数多于实际找到的
 * MTrk、或时间超出可导出范围被丢弃的音符，同样计数明示。
 */
/** 批量导出共用此 core2 解析口径，不再走旧 MidiEngine 严格口径。 */
internal fun parseWorkshopSong(
    bytes: ByteArray,
    fileName: String,
    knownNoteCount: Int = 0,
): Ui2WsParsed {
    // 解析前音符门（同编辑器 legacyDegradeReason 口径
    // 30 万）：进工坊自动解析+估算+预览三份拷贝，
    // 超限明示不解析，不等 OOM 闪退。已知数来自曲库
    // 扫描，未知（0）时解析后按实际数再拦下游拷贝。
    if (knownNoteCount >
        ParsedMidi.LEGACY_DUAL_PARSE_NOTE_LIMIT
    ) {
        throw CoreMidiParseException(
            "本曲 $knownNoteCount 个音符，超过工坊上限 " +
                "${ParsedMidi.LEGACY_DUAL_PARSE_NOTE_LIMIT} 个，" +
                "工坊已降级不解析以避免解析/估算/预览" +
                "多份拷贝占满内存；播放不受影响",
        )
    }
    if (bytes.size > CoreMidi.MAX_INPUT_BYTES) {
        throw CoreMidiParseException(
            "文件 ${bytes.size / 1024 / 1024}MB 超过上限 " +
                "${CoreMidi.MAX_INPUT_BYTES / 1024 / 1024}MB，未解析",
        )
    }
    // chunk 扫描：数实际 MTrk、找尾部截断的 chunk
    var declaredTracks = 0
    var foundTracks = 0
    var truncatedChunkAt = -1 // 声明长度越界的 chunk 头位置
    var truncatedDeclared = 0L
    var truncatedRemain = 0L
    if (bytes.size >= 14 &&
        String(bytes, 0, 4, Charsets.US_ASCII) == "MThd"
    ) {
        fun u16(i: Int) =
            ((bytes[i].toInt() and 0xFF) shl 8) or (bytes[i + 1].toInt() and 0xFF)
        fun u32(i: Int) =
            ((bytes[i].toLong() and 0xFF) shl 24) or
                ((bytes[i + 1].toLong() and 0xFF) shl 16) or
                ((bytes[i + 2].toLong() and 0xFF) shl 8) or
                (bytes[i + 3].toLong() and 0xFF)
        declaredTracks = u16(10)
        val headerLen = u32(4)
        var pos = if (headerLen in 6..bytes.size.toLong()) {
            8 + headerLen.toInt()
        } else {
            bytes.size // 头损坏交给 CoreMidi 报，不在这里越界
        }
        while (pos + 8 <= bytes.size && foundTracks < declaredTracks) {
            val len = u32(pos + 4)
            val remain = (bytes.size - pos - 8).toLong()
            if (len > remain) {
                truncatedChunkAt = pos
                truncatedDeclared = len
                truncatedRemain = remain
                break
            }
            if (String(bytes, pos, 4, Charsets.US_ASCII) == "MTrk") {
                foundTracks++
            }
            pos += 8 + len.toInt()
        }
    }
    val parseBytes = if (truncatedChunkAt >= 0) {
        // 挽救：把截断 chunk 的声明长度钳到实际剩余字节，
        // core2 解析已完整部分；尾部缺失在 warning 明示。
        bytes.copyOf().also { copy ->
            val remain = truncatedRemain
            copy[truncatedChunkAt + 4] = (remain shr 24).toByte()
            copy[truncatedChunkAt + 5] = (remain shr 16).toByte()
            copy[truncatedChunkAt + 6] = (remain shr 8).toByte()
            copy[truncatedChunkAt + 7] = remain.toByte()
        }
    } else {
        bytes
    }
    val core = try {
        // 复用播放同源缓存：正在播的歌命中免重解析
        CoreMidi.parseCached(parseBytes)
    } catch (e: CoreMidiParseException) {
        // 超限类错误补上限数字，不只说"损坏"
        val msg = e.message ?: "解析失败"
        throw CoreMidiParseException(
            when {
                "音符太多" in msg ->
                    "音符超过上限 ${CoreMidi.MAX_NOTES} 个，未解析（不完整）"
                "事件太多" in msg ->
                    "事件超过上限 ${CoreMidi.MAX_EVENTS} 个，未解析（不完整）"
                else -> msg
            },
        )
    }
    if (core.notes.size >
        ParsedMidi.LEGACY_DUAL_PARSE_NOTE_LIMIT
    ) {
        throw CoreMidiParseException(
            "本曲 ${core.notes.size} 个音符，超过工坊上限 " +
                "${ParsedMidi.LEGACY_DUAL_PARSE_NOTE_LIMIT} 个，" +
                "工坊已降级不生成估算/预览拷贝以避免" +
                "占满内存；播放不受影响",
        )
    }
    // program 时间线：音符取其开始时刻的乐器（与旧口径一致）
    val programEvents = core.events.filter {
        it.kind == CoreEvent.PROGRAM_CHANGE
    }
    val programs = IntArray(16)
    var programIndex = 0
    var dropped = 0
    val notes = ArrayList<NoteEvent>(core.notes.size)
    for (note in core.notes) {
        while (programIndex < programEvents.size &&
            programEvents[programIndex].time <= note.start
        ) {
            val ev = programEvents[programIndex++]
            if (ev.channel in 0..15) programs[ev.channel] = ev.data1
        }
        // 时间轴异常（tick 钳制/极慢 tempo）会让 gameTick 溢出：
        // 超出可导出范围的音符计数丢弃并明示，不静默截断
        if (!note.start.isFinite() || note.start < 0.0 ||
            note.start > 1.0e8
        ) {
            dropped++
            continue
        }
        val isDrums = note.channel == 9
        val sound = if (isDrums) {
            Sound.DRUMS
        } else {
            MidiEngine.soundForProgram(programs[note.channel])
        }
        notes += NoteEvent(
            gameTick = 5 + (note.start * 20.0).roundToInt(),
            channel = note.channel,
            midi = note.pitch,
            velocity = note.velocity,
            sound = sound,
            volume = MidiEngine.volumeFor(note.velocity),
            pitch = if (isDrums) {
                MidiEngine.drumPitch(note.pitch)
            } else {
                MidiEngine.pitchFor(sound, note.pitch)
            },
        )
    }
    notes.sortBy { it.gameTick } // 稳定排序，同刻保文件序
    val byChannel = notes.groupBy { it.channel }
    val channels = core.channels.mapNotNull { info ->
        val list = byChannel[info.channel] ?: return@mapNotNull null
        ChannelInfo(
            channel = info.channel,
            program = info.program,
            noteCount = list.size,
            minMidi = list.minOf { it.midi },
            maxMidi = list.maxOf { it.midi },
            defaultSound = if (info.isDrums) {
                Sound.DRUMS
            } else {
                MidiEngine.soundForProgram(info.program)
            },
            isDrums = info.isDrums,
        )
    }
    val warnings = mutableListOf<String>()
    if (truncatedChunkAt >= 0) {
        warnings += "文件尾部截断（数据块声明 $truncatedDeclared 字节、" +
            "实际只剩 $truncatedRemain 字节）：已挽救解析 " +
            "${notes.size} 个音符，尾部缺失，导出不完整"
    } else if (declaredTracks > 0 && foundTracks < declaredTracks) {
        warnings += "文件不完整：声明 $declaredTracks 轨、实际找到 " +
            "$foundTracks 轨，已解析 ${notes.size} 个音符，导出可能缺声部"
    }
    if (dropped > 0) {
        warnings += "$dropped 个音符时间超出可导出范围，已截断丢弃"
    }
    // 弯音轮：播放能听滑音，导出/注入的命令只有固定
    // 音高，滑音带不走——明说，不静默丢（夜审第2轮）
    val bendCount = core.events.count {
        it.kind == CoreEvent.PITCH_BEND &&
            it.pitchBendValue != 8192
    }
    if (bendCount > 0) {
        warnings += "这首歌有 $bendCount 处弯音（滑音），" +
            "导出/注入后滑音不会保留，音高按原音符走"
    }
    return Ui2WsParsed(
        song = MidiSong(
            fileName = fileName,
            format = core.format,
            trackCount = if (declaredTracks > 0) {
                declaredTracks
            } else {
                foundTracks
            },
            division = core.division,
            notes = notes,
            channels = channels,
            durationSec = core.duration,
            trackNames = listOfNotNull(core.title),
        ),
        warning = warnings.joinToString("；").ifBlank { null },
    )
}

/** 回执警告拼装：警告一条不丢（旧包移除/消失
 *  歌曲/每首生成警告都进回执），空则不带前缀。 */
private fun receiptWarningText(
    warnings: List<String>,
): String {
    val picked = warnings.filter { it.isNotBlank() }
        .distinct()
    return if (picked.isEmpty()) {
        ""
    } else {
        " 回执警告：" + picked.joinToString("；")
    }
}

/**
 * 导出常驻单例：面板最小化/关闭重开不取消在跑的
 * 导出与存档线任务，进度/回执/再次保存跨面板存活。
 * scope 用 SupervisorJob+Default，单任务失败不连带
 * 其余任务；状态全 mutableState，面板委托读写。
 */
private object Ui2WorkshopExportStore {
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    val exporting = mutableStateOf(false)
    val progress = mutableStateOf(0f)
    val stage = mutableStateOf("")
    val exportJob = mutableStateOf<Job?>(null)
    val status = mutableStateOf<String?>(null)
    val statusError = mutableStateOf(false)
    val receipt = mutableStateOf<Ui2Receipt?>(null)
    val lastExport =
        mutableStateOf<Triple<File, String, String?>?>(null)
}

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
    archivePick: Pair<File, Long>? = null,
    onPickArchive: () -> Unit = {},
    onExport: (
        File, String, String, String,
        (Boolean, String?) -> Unit,
    ) -> Unit,
) {
    val context = LocalContext.current
    var tab by rememberSaveable(key = "ws_tab") {
        mutableIntStateOf(0)
    } // 0流水线 1记录
    // 恢复值钳制：旧版/损坏存档 tab 越界时分段控件
    // selectedIndex 裸传会首帧崩；使用处亦钳制兜底。
    LaunchedEffect(Unit) { tab = tab.coerceIn(0, 1) }
    // expanded 不恢复：恢复到 05 模拟器步会在首帧就
    // 构建模拟器（解析/估算未完叠三份拷贝闪退）。
    // 进面板恒落 01，用户点开模拟器才构建。
    var expanded by remember { mutableIntStateOf(0) }
    // 开局方式：进流水线先弹卡选，持久化上次作预选
    var methodName by rememberSaveable(key = "ws_method") {
        mutableStateOf(
            context.getSharedPreferences(
                "workshop", Context.MODE_PRIVATE,
            ).wsString(
                "pipelineMethod",
                Ui2PipelineMethod.FUNCTION_SINGLE.name,
            ) ?: Ui2PipelineMethod.FUNCTION_SINGLE.name,
        )
    }
    val method = Ui2PipelineMethod.entries.firstOrNull {
        it.name == methodName
    } ?: Ui2PipelineMethod.FUNCTION_SINGLE
    // 方式弹窗不恢复：进面板恒先选方式，选定前
    // 解析/估算/预览不启动（methodChosen 门）。
    var showMethodPicker by rememberSaveable(key = "ws_show_method") {
        mutableStateOf(true)
    }
    // 首帧不叠弹窗：窗口入场（Genie+模糊）先走完，
    // 约 400ms 后再挂方式弹窗，避免首帧三重叠加
    // 卡死/闪退；延时期间 methodChosen 仍为 false，
    // 解析/估算/预览不启动。手动重开已 armed 即时弹。
    var methodPickerArmed by remember {
        mutableStateOf(false)
    }
    LaunchedEffect(Unit) {
        delay(400)
        methodPickerArmed = true
    }
    var methodChosen by rememberSaveable(key = "ws_method_chosen") {
        mutableStateOf(false)
    }
    // 勾多首自动切批量前的方式：勾回1首回切它，
    // 行为包意图不被改成注入（夜审P1）
    var preBatchMethodName by rememberSaveable(key = "ws_pre_batch_method") {
        mutableStateOf(
            Ui2PipelineMethod.FUNCTION_SINGLE.name,
        )
    }
    fun persistMethod(name: String) {
        context.getSharedPreferences(
            "workshop", Context.MODE_PRIVATE,
        ).edit().putString("pipelineMethod", name).apply()
    }

    val wsOptions = remember { WorkshopPrefs.loadOptions(context) }
    var pickedId by rememberSaveable(key = "ws_picked_id") {
        mutableStateOf(wsOptions.pickedSongId)
    }
    val picked = songs.firstOrNull { it.id == pickedId }
    val song = picked ?: currentSong ?: songs.firstOrNull()
    val displayNames = remember(songs) {
        libraryDisplayNames(songs, loadLibraryAliases(context))
    }
    fun displayTitle(s: Song?): String = s?.let {
        // 库外曲（正在播放但不在列表）兜底也剥哈希前缀，
        // 不裸露 "<hash>原名"/纯哈希
        displayNames[it.id]
            ?: CoreLibrary.stripHashPrefix(it.title)
            ?: "未命名曲目"
    } ?: "音乐"
    // 单一来源状态：选择器决定全屏逻辑，默认工坊所选歌。
    // 自定义名只有一份，按来源键存（song:<id> /
    // archive:<存档路径>），默认值由当前来源自动填好，
    // 改了立刻进预览/生成/回执；切来源不串名。
    var sourceKindName by rememberSaveable(key = "ws_source_kind") {
        mutableStateOf(Ui2SourceKind.SONG.name)
    }
    val sourceKind = Ui2SourceKind.entries.firstOrNull {
        it.name == sourceKindName
    } ?: Ui2SourceKind.SONG
    var sourceNameEdits by remember {
        mutableStateOf<Map<String, String>>(emptyMap())
    }
    var sourceCommandEdits by remember {
        mutableStateOf<Map<String, String>>(emptyMap())
    }
    // 每首歌折叠管理 + 文件拆分三档智能/自定义：
    // mode 持久化 fewer/balanced/lighter/custom，旧
    // bucketLineCapManual bool 迁移（manual→custom）
    // 并同步保留；滑杆+16chips 已退场（Ui2SplitMode）。
    var songManageExpanded by rememberSaveable(key = "ws_song_manage") {
        mutableStateOf(true)
    }
    var bucketLineCap by remember {
        mutableIntStateOf(Ui2SplitModeStore.loadCap(context))
    }
    var bucketSplitMode by remember {
        mutableStateOf(Ui2SplitModeStore.loadMode(context))
    }
    fun selectSplitMode(mode: Ui2SplitMode, cap: Int) {
        bucketSplitMode = mode
        bucketLineCap = cap.coerceIn(10, 9000)
        Ui2SplitModeStore.save(context, mode, bucketLineCap)
    }
    // 智能档随当前曲目重算有效 cap（生成侧同步，
    // mode 不动；无歌不落盘污染默认）
    fun applyEffectiveSplitCap(cap: Int) {
        val value = cap.coerceIn(10, 9000)
        if (bucketLineCap != value) {
            bucketLineCap = value
            Ui2SplitModeStore.saveEffectiveCap(context, value)
        }
    }
    // 01 多选勾选（供 06 函数注入自动识别单/多）：
    // 分开，勾选不切歌；持久化换行分隔 id。
    var batchIds by remember {
        mutableStateOf(
            context.getSharedPreferences(
                "workshop", Context.MODE_PRIVATE,
            ).wsString("batchSongIds", "")
                ?.split("\n")?.filter { it.isNotBlank() }
                ?.toSet() ?: emptySet(),
        )
    }
    fun setBatchIds(ids: Set<String>) {
        batchIds = ids
        context.getSharedPreferences(
            "workshop", Context.MODE_PRIVATE,
        ).edit().putString(
            "batchSongIds", ids.joinToString("\n"),
        ).apply()
    }
    var batchSearch by rememberSaveable(key = "ws_batch_search") {
        mutableStateOf("")
    }
    var selectedArchivePath by rememberSaveable(key = "ws_archive_path") {
        mutableStateOf<String?>(null)
    }
    fun songSourceKey(): String = "song:" + (song?.id ?: "none")
    fun songDefaultName(): String = displayTitle(song)
    fun songExportTitle(): String =
        sourceNameEdits[songSourceKey()]?.trim()
            ?.ifBlank { null } ?: songDefaultName()

    var syntaxTick by remember { mutableIntStateOf(0) }
    // 语法聚焦重读：设置页改了语法、工坊窗常驻不重建时，
    // 旧 remember(syntaxTick) 永远读旧值。每帧重读落盘样式名
    // 作 remember 键（SharedPreferences 内存读），切回工坊
    // 触发重组即生效；回前台 ON_RESUME 再 bump 一次强制重读。
    DisposableEffect(context) {
        val lifecycle =
            (context as? androidx.activity.ComponentActivity)?.lifecycle
        if (lifecycle == null) {
            onDispose { }
        } else {
            val observer = LifecycleEventObserver { _, event ->
                if (event == Lifecycle.Event.ON_RESUME) syntaxTick++
            }
            lifecycle.addObserver(observer)
            onDispose { lifecycle.removeObserver(observer) }
        }
    }
    val storedStyleName = WorkshopPrefs.styleName(context)
    val commandStyle = remember(syntaxTick, storedStyleName) {
        CommandStyle.entries.firstOrNull {
            it.name == storedStyleName
        } ?: CommandStyle.NETEASE
    }
    val previewSyntax = when (commandStyle) {
        CommandStyle.INTERNATIONAL -> CommandSyntax.INTERNATIONAL
        else -> CommandSyntax.NETEASE
    }
    var mismatchKey by remember { mutableStateOf("") }
    // 语法被外部改掉后，旧语法的警告确认不带到新语法
    LaunchedEffect(commandStyle) { mismatchKey = "" }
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

    var layoutName by rememberSaveable(key = "ws_layout") {
        mutableStateOf(wsOptions.layoutName)
    }
    val layout = LayoutKind.entries.firstOrNull { it.name == layoutName }
        ?: LayoutKind.SPIRAL
    var soundOverrides by remember {
        mutableStateOf<Map<Int, Sound>>(emptyMap())
    }
    var mutedVoices by remember { mutableStateOf<Set<Int>>(emptySet()) }
    var layerEnabled by rememberSaveable(key = "ws_layer_enabled") {
        mutableStateOf(wsOptions.layerEnabled)
    }
    var layerSoundName by rememberSaveable(key = "ws_layer_sound") {
        mutableStateOf(wsOptions.layerSoundName)
    }
    val layerSound = Sound.entries.firstOrNull { it.name == layerSoundName }
        ?: Sound.BELL
    // 塔生成坐标（27.8.27）：默认出生点附近，
    // 自定义 XYZ 为占地最小角。
    var towerOriginCustom by rememberSaveable(key = "ws_tower_custom") {
        mutableStateOf(false)
    }
    var towerXText by rememberSaveable(key = "ws_tower_x") {
        mutableStateOf("0")
    }
    var towerYText by rememberSaveable(key = "ws_tower_y") {
        mutableStateOf("10")
    }
    var towerZText by rememberSaveable(key = "ws_tower_z") {
        mutableStateOf("4")
    }
    // 结构名手填（与 iOS 对齐）：空=按曲名智能名，
    // 禁 minecraft 命名空间，校验在 MusicExporter。
    var structureNameText by rememberSaveable(
        key = "ws_structure_name",
    ) {
        mutableStateOf("")
    }
    var presetEnabled by rememberSaveable(key = "ws_preset_enabled") {
        mutableStateOf(wsOptions.presetEnabled)
    }
    var presetBlockId by rememberSaveable(key = "ws_preset_block") {
        mutableStateOf(
            InventoryPreset.sanitizedBlockId(
                wsOptions.presetBlockId,
            ),
        )
    }
    var presetSlot by rememberSaveable(key = "ws_preset_slot") {
        mutableIntStateOf(wsOptions.presetSlot.coerceIn(0, 35))
    }
    var presetCount by rememberSaveable(key = "ws_preset_count") {
        mutableIntStateOf(wsOptions.presetCount.coerceIn(1, 64))
    }
    // 导出目的地（选择项，不强制）：只导出文件（默认）/
    // 直接导入 MC（失败回退保存文件）
    var directImportMc by rememberSaveable(key = "ws_direct_import") {
        mutableStateOf(false)
    }
    // 存档加密选择：落盘到与 WorkshopPrefs 同一 prefs
    // 文件的独立键，重启/杀进程后仍在。显式标记单独
    // 一键：没点选过（explicit=false）注入副本默认跟随
    // 原存档加密状态（saveEncryptionAutoFollow=true），
    // 不默认把网易加密存档转明文；用户显式点选明文/加密
    // 后才按选择输出（autoFollow=false）。旧版无显式键：
    // 存的是加密必是本人点选过，按显式算；存的是明文
    // 分不清默认还是点选，按未显式算（点一次即显式）。
    // 新建世界（无原存档可跟随）未显式时默认明文。
    val encryptionPrefs = remember {
        context.applicationContext.getSharedPreferences(
            "midi_player",
            android.content.Context.MODE_PRIVATE,
        )
    }
    var saveEncryptionName by rememberSaveable(key = "ws_save_encryption") {
        mutableStateOf(
            encryptionPrefs
                .wsString("workshop_save_encryption", null)
                ?.takeIf { name ->
                    SaveEncryption.entries.any { it.name == name }
                } ?: SaveEncryption.DECRYPTED.name,
        )
    }
    var saveEncryptionExplicit by rememberSaveable(
        key = "ws_save_encryption_explicit",
    ) {
        mutableStateOf(
            if (encryptionPrefs.contains(
                    "workshop_save_encryption_explicit",
                )
            ) {
                encryptionPrefs.wsBoolean(
                    "workshop_save_encryption_explicit", false,
                )
            } else {
                saveEncryptionName ==
                    SaveEncryption.ENCRYPTED.name
            },
        )
    }
    val saveEncryption = SaveEncryption.entries.firstOrNull {
        it.name == saveEncryptionName
    } ?: SaveEncryption.DECRYPTED
    // 导出选项实际值：未显式时新建世界默认明文（注入靠
    // autoFollow 跟随原存档，选项值此时不决定副本状态）
    val effectiveSaveEncryption = if (saveEncryptionExplicit) {
        saveEncryption
    } else {
        SaveEncryption.DECRYPTED
    }
    LaunchedEffect(saveEncryptionName, saveEncryptionExplicit) {
        encryptionPrefs.edit()
            .putString("workshop_save_encryption", saveEncryptionName)
            .putBoolean(
                "workshop_save_encryption_explicit",
                saveEncryptionExplicit,
            )
            .apply()
    }
    var applyMixer by rememberSaveable(key = "ws_apply_mixer") {
        mutableStateOf(false)
    }
    var mixerConfirmed by remember { mutableStateOf(false) }
    // 移调也重置混音警告确认：确认后改移调不再警告
    // 会让整首变调静默进包（夜审P2）
    LaunchedEffect(mutedChannels, soloChannels, channelUserVolumes, applyMixer, transpose) {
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
    var parseWarning by remember { mutableStateOf<String?>(null) }
    // 选曲/估算代际：快速切换时旧解析/估算结果不得覆盖新选
    var parseGeneration by remember { mutableIntStateOf(0) }
    var estimateGeneration by remember { mutableIntStateOf(0) }
    // 注入：选完存档先弹确认；警告拦截后保留重试入口免重选
    var pendingInject by remember { mutableStateOf<Pair<File, Long>?>(null) }
    var injectRetry by remember { mutableStateOf<File?>(null) }
    var estimate by remember { mutableStateOf<Estimate?>(null) }
    var samples by remember { mutableStateOf<List<String>>(emptyList()) }
    var density by remember { mutableStateOf<List<Float>>(emptyList()) }
    var estimating by remember { mutableStateOf(false) }
    var side by remember { mutableIntStateOf(16) }
    // 导出状态委托常驻单例：最小化不丢进度/回执，
    // 在跑任务不随面板销毁取消（见单例注释）。
    var exporting by Ui2WorkshopExportStore.exporting
    var progress by Ui2WorkshopExportStore.progress
    var stage by Ui2WorkshopExportStore.stage
    var exportJob by Ui2WorkshopExportStore.exportJob
    var status by Ui2WorkshopExportStore.status
    var statusError by Ui2WorkshopExportStore.statusError

    // 存档压缩包导入识别（同步 iOS 27.4.8）：进来状态
    // 明示、打包保持状态、加密/解密选了才改。安卓不做
    // 文件夹授权入口（Android/data 选不到），压缩包主路。
    var archiveSaves by remember {
        mutableStateOf<List<McArchiveImport.SaveEntry>>(emptyList())
    }
    var archiveBusy by remember { mutableStateOf(false) }
    // playsound 扫描转换（存档来源）：按存档目录存结果，
    // 但界面只认选中的那一个存档条目，其余不混排。
    var archiveScans by remember {
        mutableStateOf<Map<String, McPlaysoundScan.ScanResult>>(
            emptyMap(),
        )
    }
    var copiedPlayCommand by remember { mutableStateOf<String?>(null) }
    var pendingInjectKind by remember {
        mutableStateOf(Ui2ExportKind.INJECT)
    }
    // 回执/再次保存绑来源键：只在当前来源下显示；
    // 同样委托常驻单例，导出途中最小化完成回执不丢。
    var receipt by Ui2WorkshopExportStore.receipt
    var lastExport by Ui2WorkshopExportStore.lastExport
    // 选方式：状态隔离——清回执/状态/复制/警告/
    // 待注入，来源按方式定，展开落 01，其它
    // 方式控件与回执不串进来。
    fun chooseMethod(next: Ui2PipelineMethod) {
        methodChosen = true
        methodName = next.name
        context.getSharedPreferences(
            "workshop", Context.MODE_PRIVATE,
        ).edit().putString("pipelineMethod", next.name)
            .apply()
        showMethodPicker = false
        receipt = null
        lastExport = null
        status = null
        statusError = false
        copiedPlayCommand = null
        mismatchKey = ""
        pendingInject = null
        injectRetry = null
        tab = 0
        expanded = 0
        sourceKindName = if (
            next == Ui2PipelineMethod.ARCHIVE_MUSIC
        ) {
            Ui2SourceKind.ARCHIVE.name
        } else {
            Ui2SourceKind.SONG.name
        }
        if (next == Ui2PipelineMethod.FUNCTION_MULTI &&
            songs.count { it.id in batchIds } < 2
        ) {
            status = "多首批量：在 01 勾选 2 首以上，" +
                "06 自动切批量控件。"
        }
        if (next == Ui2PipelineMethod.FUNCTION_SINGLE ||
            next == Ui2PipelineMethod.FUNCTION_PACK
        ) {
            preBatchMethodName = next.name
            val checkedCount =
                songs.count { it.id in batchIds }
            if (checkedCount >= 2) {
                status = "已勾选 $checkedCount 首，当前" +
                    "「${next.title}」只处理所选 1 首，" +
                    "其余勾选不会处理；要批量请切" +
                    "「多首批量函数注入」。"
                statusError = false
            }
        }
    }
    // 自动识别单选/多选 + 勾 1 首同步单选：
    // 函数方式内勾多首切批量、勾回 1 首切单首。
    // 键用 id 集合：songs 列表身份随播放/曲库刷新
    // 变化时不重跑自动单/多切换（整屏重组连带）
    val songIds = remember(songs) { songs.map { it.id }.toSet() }
    LaunchedEffect(batchIds, songIds) {
        // 手选曲被删:清失效 pickedId 并明说,不静默
        // 兜底当前/首曲还显示为已选(夜审P3,与iOS同口径)
        if (pickedId != null && songs.isNotEmpty() &&
            songs.none { it.id == pickedId }
        ) {
            pickedId = null
            status = "之前手选的那首已不在曲库," +
                "已切回跟随正在播放/列表首曲"
            statusError = false
        }
        val checked = songs.filter { it.id in batchIds }
        if (checked.size == 1 &&
            pickedId != checked[0].id
        ) {
            pickedId = checked[0].id
        }
        if (checked.size >= 2 &&
            (method == Ui2PipelineMethod.FUNCTION_SINGLE ||
                method == Ui2PipelineMethod.FUNCTION_PACK)
        ) {
            preBatchMethodName = method.name
            methodName =
                Ui2PipelineMethod.FUNCTION_MULTI.name
            persistMethod(methodName)
            receipt = null
            lastExport = null
        } else if (checked.size <= 1 &&
            !showMethodPicker &&
            method == Ui2PipelineMethod.FUNCTION_MULTI
        ) {
            methodName = Ui2PipelineMethod.entries
                .firstOrNull { it.name == preBatchMethodName }
                ?.name
                ?: Ui2PipelineMethod.FUNCTION_SINGLE.name
            persistMethod(methodName)
            receipt = null
            lastExport = null
        }
    }
    val selectedArchiveEntry = archiveSaves.firstOrNull {
        it.dir.path == selectedArchivePath
    } ?: archiveSaves.firstOrNull()
    val selectedArchiveScan = selectedArchiveEntry?.let {
        archiveScans[it.dir.path]
    }
    fun archiveSourceKey(
        entry: McArchiveImport.SaveEntry?,
    ): String = "archive:" + (entry?.dir?.path ?: "none")
    fun archiveDefaultName(
        entry: McArchiveImport.SaveEntry,
    ): String = archiveScans[entry.dir.path]?.detectedTitle
        ?.takeIf { it.isNotBlank() } ?: entry.name
    fun archiveExportName(
        entry: McArchiveImport.SaveEntry,
    ): String = sourceNameEdits[archiveSourceKey(entry)]
        ?.trim()?.ifBlank { null } ?: archiveDefaultName(entry)
    fun currentSourceKey(): String = when (sourceKind) {
        Ui2SourceKind.SONG -> songSourceKey()
        Ui2SourceKind.ARCHIVE ->
            archiveSourceKey(selectedArchiveEntry)
    }
    fun currentSourceDefaultName(): String = when (sourceKind) {
        Ui2SourceKind.SONG -> songDefaultName()
        Ui2SourceKind.ARCHIVE -> selectedArchiveEntry?.let {
            archiveDefaultName(it)
        } ?: "存档已有音乐"
    }
    fun currentSourceName(): String = when (sourceKind) {
        Ui2SourceKind.SONG -> songExportTitle()
        Ui2SourceKind.ARCHIVE -> selectedArchiveEntry?.let {
            archiveExportName(it)
        } ?: currentSourceDefaultName()
    }
    fun currentCommandDefault(): String =
        McPlaysoundScan.sanitizeOutputName(
            currentSourceName(), "playsound",
        )
    // 指令名单源 = prefs「trackCommand:<id>」：曲库
    // 折叠区只写 prefs，工坊内存 sourceCommandEdits
    // 只是编辑草稿。旧版只在切歌 LaunchedEffect 且
    // 本地无值时才读，同曲去曲库改名回工坊（组合
    // 常驻、song.id 不变）永远拿旧名生成。现三路
    // 同步：切歌/勾选变化重读、prefs 变更监听即时
    // 同步、生成前强制重读（见各生成入口）。
    fun storedTrackCommand(id: String): String? =
        context.getSharedPreferences(
            "workshop", Context.MODE_PRIVATE,
        ).wsString("trackCommand:$id", null)
    fun adoptStoredTrackCommand(id: String) {
        val key = "song:$id"
        val local = sourceCommandEdits[key]
        // 本地非空且不合法 = 未落盘草稿（合法/清空
        // 编辑时已即时写 prefs）：不覆盖，留给校验
        // 报错拦生成，不静默换成 prefs 旧名生成
        if (local != null && local.isNotBlank() &&
            McPlaysoundScan.customCommandNameError(
                local,
            ) != null
        ) {
            return
        }
        val saved = storedTrackCommand(id)
        sourceCommandEdits = if (saved == null) {
            sourceCommandEdits - key
        } else {
            sourceCommandEdits + (key to saved)
        }
    }
    /** 生成前强制重读：当前曲 + 批量勾选全部以
     *  prefs 为准，防曲库改名后工坊拿旧名生成。 */
    fun refreshTrackCommandsFromPrefs() {
        val ids = buildSet {
            song?.id?.let { add(it) }
            addAll(batchIds)
        }
        ids.forEach { adoptStoredTrackCommand(it) }
    }
    LaunchedEffect(song?.id, batchIds) {
        refreshTrackCommandsFromPrefs()
    }
    // prefs 变更即时同步：曲库改名时工坊窗常驻
    // 不重建也能立刻拿到新名，预览随之重算
    DisposableEffect(context) {
        val prefs = context.getSharedPreferences(
            "workshop", Context.MODE_PRIVATE,
        )
        val listener =
            SharedPreferences.OnSharedPreferenceChangeListener {
                    _, key ->
                if (key != null &&
                    key.startsWith("trackCommand:")
                ) {
                    adoptStoredTrackCommand(
                        key.removePrefix("trackCommand:"),
                    )
                }
            }
        prefs.registerOnSharedPreferenceChangeListener(
            listener,
        )
        onDispose {
            prefs.unregisterOnSharedPreferenceChangeListener(
                listener,
            )
        }
    }
    fun batchSongs(): List<Song> =
        songs.filter { it.id in batchIds }
    fun batchTitle(item: Song): String =
        sourceNameEdits["song:" + item.id]?.trim()
            ?.ifBlank { null } ?: displayTitle(item)
    fun batchStoredCommand(item: Song): String? =
        sourceCommandEdits["song:" + item.id]
            ?: storedTrackCommand(item.id)
    /** 输入框显示值：未设置显默认，已清空显空不回填。 */
    fun batchCommandInput(item: Song): String =
        batchStoredCommand(item)
            ?: McPlaysoundScan.sanitizeOutputName(
                batchTitle(item), "playsound",
            )
    /** 生成有效名：已清空用默认函数名，不回填输入框。 */
    fun batchCommand(item: Song): String =
        batchStoredCommand(item)?.takeIf { it.isNotBlank() }
            ?: McPlaysoundScan.sanitizeOutputName(
                batchTitle(item), "playsound",
            )
    /** 当前来源指令名解析（单源）：本地草稿优先，
     *  无草稿时歌曲来源直读 prefs（曲库刚改的名
     *  即使监听/重读还没跑到也不拿旧默认名），
     *  存档来源无 prefs 键只认本地草稿。 */
    fun resolvedCommandEdit(): String? =
        sourceCommandEdits[currentSourceKey()]
            ?: if (sourceKind == Ui2SourceKind.SONG) {
                song?.id?.let { storedTrackCommand(it) }
            } else {
                null
            }
    /** 输入框显示值：未设置显默认，已清空显空不回填。 */
    fun currentCommandName(): String =
        resolvedCommandEdit() ?: currentCommandDefault()
    /** 是否已清空（区别于未设置）：生成用默认名。 */
    fun currentCommandCleared(): Boolean =
        resolvedCommandEdit()?.isBlank() == true
    /** 生成用自定义名：空/未设置都为 null 走默认名。 */
    fun currentCustomCommand(): String? =
        resolvedCommandEdit()
            ?.takeIf { it.isNotBlank() }
            ?.takeIf {
                McPlaysoundScan.customCommandNameError(it) == null
            }
    // 已导入存档已有函数（重名校验，目录变才重扫）
    val archiveExistingFunctions = remember(
        selectedArchiveEntry?.dir?.path,
    ) {
        ui2ExistingFunctionNames(selectedArchiveEntry?.dir)
    }
    /** 重名校验：与存档已有函数/批量内其它歌重名。 */
    fun commandDuplicateError(
        custom: String?,
        selfSongId: String? = null,
        existing: Set<String> = archiveExistingFunctions,
    ): String? {
        val name = custom?.takeIf { it.isNotBlank() }
            ?: return null
        if (name in existing) {
            return "指令名与存档已有函数 /function $name " +
                "重名，先改名再生成/注入。"
        }
        val other = batchSongs().firstOrNull {
            it.id != selfSongId &&
                batchStoredCommand(it)
                    ?.takeIf { c -> c.isNotBlank() } == name
        }
        if (other != null) {
            return "指令名与《${batchTitle(other)}》" +
                "重名（/function $name），先改名再生成/注入。"
        }
        return null
    }
    fun currentCommandError(): String? {
        val edit = resolvedCommandEdit()
        if (edit == null || edit.isBlank()) {
            val default = currentCommandDefault()
            if (default == "batch" ||
                Regex("batch_[0-9a-f]{6}").matches(default)
            ) {
                return "指令名 $default 是批量合并保留名，" +
                    "改曲名或自定义指令名。"
            }
            return null
        }
        McPlaysoundScan.customCommandNameError(edit)
            ?.let { return it }
        return commandDuplicateError(
            edit,
            selfSongId = if (
                sourceKind == Ui2SourceKind.SONG
            ) {
                song?.id
            } else {
                null
            },
        )
    }
    // 批量结构 sourceKey 是 batch-structure: 前缀，
    // 旧判断只认 batch: 致其完成卡永不显示（夜审P1）
    fun isBatchKey(key: String?): Boolean =
        key?.startsWith("batch:") == true ||
            key?.startsWith("batch-structure:") == true ||
            key?.startsWith("batch-tower:") == true
    val visibleReceipt = receipt?.takeIf {
        it.sourceKey == currentSourceKey() ||
            isBatchKey(it.sourceKey)
    }
    val visibleLastExport = lastExport?.takeIf {
        it.third == currentSourceKey() ||
            isBatchKey(it.third)
    }
    // 批量拆分估算缓存：summaryFor/完成卡/批量卡
    // 每帧重组反复调用，同一首同参数只算一次
    val batchSplitCache = remember {
        mutableMapOf<String, McPlaysoundScan.SplitEstimate>()
    }
    fun batchSplit(item: Song): McPlaysoundScan.SplitEstimate {
        // 批量每桶下限 4000 与生成同口径，估算不拿
        // 未 floor 的 cap 算文件数。
        val cap = maxOf(bucketLineCap, 4000)
        val key = item.id + "|" + item.noteCount + "|" +
            item.duration + "|" + cap
        batchSplitCache[key]?.let { return it }
        if (batchSplitCache.size > 512) batchSplitCache.clear()
        val raw = McPlaysoundScan.splitEstimate(
            item.noteCount,
            (item.duration * 20).toInt(),
            bucketLineCap = cap,
        )
        // 合并单包每首文件 = 桶 + start + stop，
        // 共享 manifest/tick.json/tick/sched 只算一次
        // （batchTotalFiles 的 +4），警告按此口径。
        val result = raw.copy(
            fileCount = raw.bucketCount + 2,
            warning = when {
                raw.maxBucketLines > cap ->
                    "单 tick 音符过量，单文件超上限，" +
                        "已按整 tick 入桶不丢音。"
                cap >= 6000 ->
                    "每桶 $cap 行偏大：文件更少，但每 " +
                        "tick 要逐行求值整桶，网易可能卡。"
                else -> null
            },
        )
        batchSplitCache[key] = result
        return result
    }
    fun batchTotalFiles(): Int =
        batchSongs().sumOf { batchSplit(it).bucketCount + 2 } + 4
    fun batchWarning(): String? {
        // 批量内重名按生成有效名查（已清空走默认名），
        // 点名哪两首；batch/batch_哈希保留名拦截。
        val items = batchSongs()
        val effective = items.map { batchCommand(it) }
        for ((index, name) in effective.withIndex()) {
            if (name == "batch" ||
                Regex("batch_[0-9a-f]{6}").matches(name)
            ) {
                return "《${batchTitle(items[index])}》" +
                    "指令名 $name 是批量合并保留名，" +
                    "改曲名或自定义指令名。"
            }
            val prev = effective.indexOf(name)
            if (prev < index) {
                return "指令名重复：《${batchTitle(items[prev])}》" +
                    "与《${batchTitle(items[index])}》" +
                    "都是 /function $name，先改掉重复的。"
            }
        }
        for (item in batchSongs()) {
            val custom = batchStoredCommand(item)
                ?.takeIf { it.isNotBlank() } ?: continue
            McPlaysoundScan.customCommandNameError(custom)
                ?.let {
                    return "《${batchTitle(item)}》$it"
                }
            commandDuplicateError(custom, selfSongId = item.id)
                ?.let {
                    return "《${batchTitle(item)}》$it"
                }
        }
        val total = batchTotalFiles()
        return when {
            total > 150 ->
                "总文件数 $total 个偏多：第一次进游戏" +
                    "加载会很慢（几百个文件可能卡在" +
                    "加载）。建议减少勾选，或把每桶" +
                    "行数调大减少文件。"
            total > 60 ->
                "总文件数 $total 个：第一次进游戏" +
                    "加载会变慢，文件越多越慢；" +
                    "可调大每桶行数减少文件。"
            else -> null
        }
    }
    // 智能拆分档随当前来源重算有效 cap：批量按总
    // 复杂度、存档来源按扫描、单首按工坊所选歌；生成
    // 前就同步，不等打开 06 才生效。custom 不动。
    val splitNotesNow = when {
        batchSongs().size >= 2 ->
            batchSongs().sumOf { it.noteCount }
        sourceKind == Ui2SourceKind.ARCHIVE ->
            selectedArchiveScan?.playsoundCount ?: 0
        else -> song?.noteCount ?: 0
    }
    val splitTicksNow = when {
        batchSongs().size >= 2 -> batchSongs()
            .maxOfOrNull { (it.duration * 20).toInt() } ?: 0
        sourceKind == Ui2SourceKind.ARCHIVE ->
            selectedArchiveScan?.durationTicks ?: 0
        else -> ((song?.duration ?: 0.0) * 20).toInt()
    }
    LaunchedEffect(
        bucketSplitMode, splitNotesNow, splitTicksNow,
    ) {
        if (bucketSplitMode != Ui2SplitMode.CUSTOM &&
            splitNotesNow > 0
        ) {
            applyEffectiveSplitCap(
                ui2SplitChoiceFor(
                    bucketSplitMode, bucketLineCap,
                    splitNotesNow, splitTicksNow,
                ).cap,
            )
        }
    }
    // 分享保留件（完成卡与批量紧凑卡共用）
    fun shareExportFile(file: File, name: String) {
        if (!file.isFile || file.length() <= 0) {
            lastExport = null
            status = "导出缓存已不存在，请重新生成"
            statusError = true
            return
        }
        try {
            val uri = FileProvider.getUriForFile(
                context,
                "ci.kz.kotiya.midiplayer.fileprovider",
                file,
            )
            val intent = Intent(Intent.ACTION_SEND).apply {
                type = "*/*"
                putExtra(Intent.EXTRA_STREAM, uri)
                putExtra(Intent.EXTRA_TITLE, name)
                addFlags(
                    Intent.FLAG_GRANT_READ_URI_PERMISSION,
                )
            }
            context.startActivity(
                Intent.createChooser(intent, "分享 $name"),
            )
            status = "已打开系统分享面板；安卓不回传" +
                "是否真正发出去，所以不落导出记录。" +
                "需要留档请用下方保存。"
            statusError = false
        } catch (e: Exception) {
            status = "分享失败：" + (e.message ?: "未知错误")
            statusError = true
        }
    }
    // 交保存框的是保留件的副本：副本被主界面删除不影响
    // 再次保存。两来源共用同一条交接/回执通道。
    fun handOffExport(
        retained: File, name: String,
        detail: String = receipt?.recordDetail() ?: "",
    ) {
        Ui2WorkshopExportStore.scope.launch {
            try {
                val (copy, fileReceipt) =
                    withContext(Dispatchers.IO) {
                        val dir = File(context.cacheDir, "exports")
                            .apply { mkdirs() }
                        val target = File.createTempFile(
                            "ws-save-", "-" + name, dir,
                        )
                        try {
                            target to MusicExporter.copyAtomically(
                                retained, target,
                            )
                        } catch (e: Throwable) {
                            target.delete()
                            throw e
                        }
                    }
                status = "副本已回读校验：" +
                    "${fileReceipt.sizeBytes / 1024} KB" +
                    " · SHA ${fileReceipt.shortSha}，" +
                    "选择保存位置落盘"
                statusError = false
                val recordKey = receipt?.let {
                    it.kind + "|" + it.fingerprint + "|" +
                        it.fileName
                } ?: (retained.absolutePath + "|" +
                    retained.length())
                // 单例 scope 在 Default 线程，保存框
                // 交接回主线程调（与旧版 Main 口径一致）。
                withContext(Dispatchers.Main) {
                    onExport(copy, name, detail, recordKey) {
                        saved, message ->
                        if (saved) {
                            status =
                                "已保存「${message ?: name}」"
                            statusError = false
                        } else {
                            status = "已生成但还没保存：" +
                                (message ?: "已取消保存") +
                                "。可用完成卡再次保存/分享。"
                            statusError = false
                        }
                    }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                status = "保存准备失败：" +
                    (e.message ?: "未知错误")
                statusError = true
            }
        }
    }
    fun retainExport(
        file: File,
        name: String,
        sourceKey: String,
    ) {
        val previous = lastExport?.first
        lastExport = Triple(file, name, sourceKey)
        if (previous != null && previous != file) {
            previous.delete()
        }
    }
    // 已消费守卫同 savePick：面板重组不重复导入
    // 同一压缩包清掉扫描结果与改名（夜审P2）
    var consumedArchivePick by rememberSaveable(key = "ws_consumed_archive") {
        mutableStateOf(0L)
    }
    LaunchedEffect(archivePick) {
        val pick = archivePick ?: return@LaunchedEffect
        if (pick.second == consumedArchivePick) {
            return@LaunchedEffect
        }
        consumedArchivePick = pick.second
        archiveBusy = true
        try {
            val result = withContext(Dispatchers.IO) {
                McArchiveImport.importArchive(
                    pick.first,
                    File(context.cacheDir, "mc-archive-imports"),
                )
            }
            archiveSaves = result.saves
            archiveScans = emptyMap()
            selectedArchivePath =
                result.saves.firstOrNull()?.dir?.path
            sourceNameEdits = sourceNameEdits.filterKeys {
                !it.startsWith("archive:")
            }
            copiedPlayCommand = null
            status = "已导入「${result.archiveName}」：" +
                result.saves.joinToString("；") {
                    "${it.name}（进来是${it.encryptionLabel}）"
                }
            statusError = false
        } catch (e: CancellationException) {
            throw e
        } catch (e: Throwable) {
            archiveSaves = emptyList()
            status = "导入压缩包失败：" + wsFailureText(e)
            statusError = true
        } finally {
            archiveBusy = false
        }
    }
    fun archiveAction(
        entry: McArchiveImport.SaveEntry,
        action: String,
    ) {
        if (archiveBusy) return
        archiveBusy = true
        Ui2WorkshopExportStore.scope.launch {
            try {
                when (action) {
                    "repackage" -> {
                        val displayName = entry.name.replace(
                            Regex("[\\/:*?\"<>|]"), "_",
                        ) + ".zip"
                        val out = withContext(Dispatchers.IO) {
                            val dir = File(
                                context.cacheDir, "exports",
                            ).apply { mkdirs() }
                            // 唯一临时名：固定缓存名并发/
                            // 重入会互相覆盖
                            val target = File.createTempFile(
                                "ws-repackage-",
                                "-" + displayName, dir,
                            )
                            McArchiveImport.repackage(
                                entry.dir, target,
                            ).outFile
                        }
                        status = "已按进来状态打包「${entry.name}」" +
                            "（${entry.encryptionLabel}），选择保存位置"
                        statusError = false
                        onExport(
                            out, displayName,
                            "形式：存档副本 zip（不注入）；" +
                                "位置：无塔，未注入任何内容；" +
                                "加解密：进来" +
                                entry.encryptionLabel +
                                "、出去同状态，未操作跟随" +
                                "原状态",
                            "repackage|" + entry.dir.absolutePath +
                                "|" + entry.encryptionLabel,
                        ) { saved, message ->
                            status = if (saved) {
                                "已保存「${message ?: displayName}」"
                            } else {
                                "已打包但还没保存：" +
                                    (message ?: "已取消保存") +
                                    "，可再次打包保存。"
                            }
                            statusError = false
                        }
                    }
                    else -> {
                        val toEncrypted = action == "encrypt"
                        val result = withContext(Dispatchers.IO) {
                            McArchiveImport.transformEncryption(
                                entry.dir, toEncrypted,
                            )
                        }
                        archiveSaves = archiveSaves.map {
                            if (it.dir == entry.dir) {
                                it.copy(
                                    encryptionState =
                                        result.stateAfter,
                                )
                            } else {
                                it
                            }
                        }
                        archiveScans[entry.dir.path]?.let { scanned ->
                            val currentNote = when (
                                result.stateAfter.label
                            ) {
                                "网易加密" -> "现在是网易加密：" +
                                    "识别结果保留，磁盘已加密回去。"
                                "解密明文" -> "现在是解密明文：" +
                                    "识别结果保留，需要时可以再" +
                                    "加密回去。"
                                else -> scanned.warnings.firstOrNull()
                                    ?: ""
                            }
                            archiveScans = archiveScans +
                                (entry.dir.path to scanned.copy(
                                    encryptionState =
                                        result.stateAfter,
                                    warnings = listOf(currentNote) +
                                        scanned.warnings.drop(1),
                                ))
                        }
                        status = result.message
                        statusError = result.warning != null
                    }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                status = "操作失败：" + wsFailureText(e)
                statusError = true
            } finally {
                archiveBusy = false
            }
        }
    }
    fun scanArchive(entry: McArchiveImport.SaveEntry) {
        if (archiveBusy) return
        selectedArchivePath = entry.dir.path
        archiveBusy = true
        val key = entry.dir.path
        status = "「${entry.name}」进来时是${entry.encryptionLabel}。" +
            if (entry.encryptionLabel == "解密明文") {
                "只读识别 playsound 序列中…"
            } else {
                "自动解密只读识别中…"
            }
        statusError = false
        Ui2WorkshopExportStore.scope.launch {
            try {
                val scanned = withContext(Dispatchers.IO) {
                    McPlaysoundScan.scan(entry.dir, entry.name)
                }
                archiveScans = archiveScans + (key to scanned)
                // 默认名自动填识别原曲名（派生值）；用户
                // 已手改的自定义名在 sourceNameEdits 里，
                // 不被扫描结果覆盖。
                if (scanned.playsoundCount > 0) {
                    status = "识别完成：" +
                        (scanned.detectedTitle?.let {
                            "原曲名「$it」· "
                        } ?: "") +
                        "${scanned.playsoundCount} 音 · " +
                        "${scanned.sequenceCount} 条序列 · " +
                        "${scanned.durationTicks} tick" +
                        if (scanned.discardedSequences > 0) {
                            "（去重/聚类丢弃 " +
                                "${scanned.discardedSequences} 条序列/" +
                                "${scanned.discardedNotes} 音）"
                        } else {
                            ""
                        } + "。输出前可改名。"
                    statusError = false
                } else {
                    status = "识别完成：${scanned.commandBlockCount} " +
                        "个命令方块里没有 playsound。"
                    statusError = true
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                status = "识别失败：" + wsFailureText(e)
                statusError = true
            } finally {
                archiveBusy = false
            }
        }
    }
    fun generateArchiveFunction(
        entry: McArchiveImport.SaveEntry,
        withBeatTableZip: Boolean,
    ) {
        if (archiveBusy) return
        if (sourceKind != Ui2SourceKind.ARCHIVE ||
            entry.dir.path != selectedArchiveEntry?.dir?.path
        ) {
            status = "当前来源不是这个存档，已取消生成"
            statusError = true
            return
        }
        val scanned = archiveScans[entry.dir.path] ?: return
        if (scanned.playsoundCount == 0) return
        // 生成前强制重读 prefs 指令名（重名校验同源）
        refreshTrackCommandsFromPrefs()
        currentCommandError()?.let {
            status = it; statusError = true; return
        }
        val customCommand = currentCustomCommand()
        archiveBusy = true
        // 启动时定死来源/名字：生成途中改名或切来源，
        // 回执仍绑启动那一份，不串到新名字下。
        val outputName = archiveExportName(entry)
        val sourceKey = archiveSourceKey(entry)
        Ui2WorkshopExportStore.scope.launch {
            try {
                val syntax = effectiveSyntax(
                    Ui2ExportKind.FUNCTION_PACK,
                )
                val fingerprint = ui2ArchiveFingerprint(
                    inject = false,
                    entryPath = entry.dir.path,
                    outputName = outputName,
                    customCommand = customCommand,
                    syntax = syntax,
                    syntaxAutoDetect = false,
                    bucketLineCap = bucketLineCap,
                    scanned = scanned,
                    withBeatTableZip = withBeatTableZip,
                )
                var receiptWarnings: List<String> = emptyList()
                var genBase = ""
                var genNotes = 0
                var displayName = ""
                val out = withContext(Dispatchers.IO) {
                    val (files, receipt) = McPlaysoundScan
                        .makeExportFilesWithReceipt(
                            scanned, outputName, syntax,
                            displayName = outputName,
                            customCommandName = customCommand,
                            bucketLineCap = bucketLineCap,
                        )
                    receiptWarnings = receipt.warnings
                    genBase = receipt.base
                    genNotes = receipt.noteCount
                    val dir = File(
                        context.cacheDir, "exports",
                    ).apply { mkdirs() }
                    if (withBeatTableZip) {
                        displayName =
                            "${receipt.base}-函数导入.zip"
                        val zipFile = File.createTempFile(
                            "ws-archive-pack-",
                            "-" + displayName, dir,
                        )
                        java.util.zip.ZipOutputStream(
                            zipFile.outputStream().buffered(),
                        ).use { zip ->
                            for (file in files) {
                                zip.putNextEntry(
                                    java.util.zip.ZipEntry(file.fileName),
                                )
                                zip.write(file.bytes)
                                zip.closeEntry()
                            }
                        }
                        zipFile
                    } else {
                        val fn = files[0]
                        displayName = fn.fileName
                        File.createTempFile(
                            "ws-archive-pack-",
                            "-" + fn.fileName, dir,
                        ).apply {
                            writeBytes(fn.bytes)
                        }
                    }
                }
                val playCommand = "/function $genBase"
                val detail = (if (withBeatTableZip) {
                    "已生成行为包与节拍表（zip），" +
                        "解压后把 .mcpack 导入游戏并在" +
                        "世界行为包里启用。"
                } else {
                    "已生成行为包，把 .mcpack 导入游戏" +
                        "并启用后进世界输入播放指令。"
                }) + " $genNotes 音 · 进世界输入 " +
                    "$playCommand 播放，停止加 _stop。" +
                    receiptWarningText(receiptWarnings)
                receipt = Ui2Receipt(
                    sourceKey, outputName, displayName,
                    playCommand, detail,
                    sourceLabel = "存档已有音乐 · ${entry.name}",
                    durationText = ui2DurationText(
                        scanned.durationTicks / 20.0,
                    ),
                    sizeText = "${out.length() / 1024} KB",
                    headline = "导出完成，未注入存档",
                    method = if (withBeatTableZip) {
                        "生成行为包 + 节拍表（zip）"
                    } else {
                        "生成函数行为包"
                    },
                    inGame = "把 .mcpack 导入游戏并在世界" +
                        "行为包里启用，进世界输入 " +
                        "$playCommand 播放，活动栏显示" +
                        "「$outputName」",
                    exportedWhat = if (withBeatTableZip) {
                        "函数行为包与节拍表 zip：$displayName"
                    } else {
                        "函数行为包：$displayName"
                    },
                    injectedWhat = "未注入存档",
                    form = if (withBeatTableZip) {
                        "行为包 + 节拍表 zip"
                    } else {
                        "函数行为包 .mcpack"
                    },
                    location = "无塔：函数行为包不占" +
                        "世界坐标，进世界启用后 " +
                        "/function 播放",
                    encryption = "不涉及存档 db：" +
                        "进来/出去均无 db，未加密/" +
                        "解密操作（来源存档进来是" +
                        entry.encryptionLabel + "）",
                    kind = "archive-pack",
                    fingerprint = fingerprint,
                )
                retainExport(out, displayName, sourceKey)
                status = detail
                statusError = false
                handOffExport(out, displayName)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                status = "生成失败：" + wsFailureText(e)
                statusError = true
            } finally {
                archiveBusy = false
            }
        }
    }
    fun injectAndExportArchive(
        entry: McArchiveImport.SaveEntry,
    ) {
        if (archiveBusy) return
        if (sourceKind != Ui2SourceKind.ARCHIVE ||
            entry.dir.path != selectedArchiveEntry?.dir?.path
        ) {
            status = "当前来源不是这个存档，已取消注入"
            statusError = true
            return
        }
        val scanned = archiveScans[entry.dir.path] ?: return
        if (scanned.playsoundCount == 0) return
        // 注入前强制重读 prefs 指令名（重名校验同源）
        refreshTrackCommandsFromPrefs()
        currentCommandError()?.let {
            status = it; statusError = true; return
        }
        val customCommand = currentCustomCommand()
        archiveBusy = true
        val outputName = archiveExportName(entry)
        val sourceKey = archiveSourceKey(entry)
        val fingerprint = ui2ArchiveFingerprint(
            inject = true,
            entryPath = entry.dir.path,
            outputName = outputName,
            customCommand = customCommand,
            syntax = effectiveSyntax(
                Ui2ExportKind.INJECT_FUNCTION,
            ),
            syntaxAutoDetect =
                commandStyle == CommandStyle.FOLLOW,
            bucketLineCap = bucketLineCap,
            scanned = scanned,
        )
        Ui2WorkshopExportStore.scope.launch {
            try {
                val pair = withContext(Dispatchers.IO) {
                    val dir = File(
                        context.cacheDir, "exports",
                    ).apply { mkdirs() }
                    val base = McPlaysoundScan
                        .sanitizeOutputName(
                            outputName, "playsound",
                        )
                    // 注入前后 zip 都用唯一临时名，
                    // 固定缓存名并发/重入会互相覆盖
                    val tmp = File.createTempFile(
                        "ws-archive-before-",
                        "-$base-注入前.zip", dir,
                    )
                    try {
                        McArchiveImport.repackage(entry.dir, tmp)
                    } catch (e: Throwable) {
                        tmp.delete()
                        throw e
                    }
                    val out = File.createTempFile(
                        "ws-archive-inject-",
                        "-$base-注入函数.zip", dir,
                    )
                    val injected = McPlaysoundScan
                        .injectFunctionIntoSaveZip(
                            tmp, out, scanned, outputName,
                            syntax = effectiveSyntax(
                                Ui2ExportKind.INJECT_FUNCTION,
                            ),
                            syntaxAutoDetect =
                                commandStyle ==
                                CommandStyle.FOLLOW,
                            displayName = outputName,
                            customCommandName = customCommand,
                            bucketLineCap = bucketLineCap,
                        )
                    val grownKB = ((out.length() -
                        tmp.length()).coerceAtLeast(0) / 1024)
                    tmp.delete()
                    Triple(out, grownKB, injected)
                }
                // 显示文件名与实际函数名同源（带内容
                // 哈希），缓存文件本身是唯一临时名
                val outFile = pair.first
                val displayName =
                    "${pair.third.base}-注入函数.zip"
                val detail = "单首函数注入完成，已导出存档副本" +
                    "（自检回读通过：${pair.third.noteCount} 音 · " +
                    "${pair.third.bucketCount} 桶），文件增长约 " +
                    "${pair.second} KB；${pair.third.encryptionNote}；" +
                    "副本已打开命令开关（原存档不动）；语法 " +
                    if (pair.third.syntax ==
                        CommandSyntax.INTERNATIONAL
                    ) {
                        "国际新语法"
                    } else {
                        "网易旧语法"
                    } + "。进世界输入 " +
                    "${pair.third.playCommand} 开始播放，输入 " +
                    "${pair.third.playCommand}_stop 停止。" +
                    receiptWarningText(pair.third.warnings)
                receipt = Ui2Receipt(
                    sourceKey, outputName, displayName,
                    pair.third.playCommand, detail,
                    sourceLabel = "存档已有音乐 · ${entry.name}",
                    durationText = ui2DurationText(
                        scanned.durationTicks / 20.0,
                    ),
                    sizeText = "增长约 ${pair.second} KB · " +
                        "共 ${outFile.length() / 1024} KB",
                    headline = "单首函数注入完成，已导出存档副本",
                    method = "单首函数注入",
                    inGame = "进副本世界输入 " +
                        "${pair.third.playCommand} 播放，" +
                        "活动栏显示「$outputName」；" +
                        "原存档不动",
                    exportedWhat = "已导出存档副本：" +
                        displayName,
                    injectedWhat = "函数行为包（${pair.third.noteCount} 音 · " +
                        "${pair.third.bucketCount} 桶，双写注册" +
                        "+命令开关）",
                    form = "函数注入存档副本 zip",
                    location = "无塔：函数行为包注入，" +
                        "不占世界坐标",
                    encryption = pair.third.encryptionNote +
                        "；未实际加密/解密，db 字节" +
                        "跟随原存档",
                    kind = "archive-inject",
                    fingerprint = fingerprint,
                )
                retainExport(outFile, displayName, sourceKey)
                status = detail
                statusError = false
                handOffExport(outFile, displayName)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                status = "注入导出失败：" + wsFailureText(e)
                statusError = true
            } finally {
                archiveBusy = false
            }
        }
    }
    fun copyPlayCommand(command: String) {
        val clipboard = context.getSystemService(
            Context.CLIPBOARD_SERVICE,
        ) as? ClipboardManager
        clipboard?.setPrimaryClip(
            ClipData.newPlainText("播放指令", command),
        )
        copiedPlayCommand = command
        status = "播放指令已复制：$command"
        statusError = false
    }
    // 混音台只对正在播放的曲有效：选曲 != 播放曲时带入
    // 无意义，开关禁用并注明，不假装已带入。
    val mixerAvailable = song != null && currentSong != null &&
        song.id == currentSong.id
    val mixerApplies = applyMixer && mixerAvailable

    LaunchedEffect(song?.id, methodChosen) {
        // 方式未选定前不解析：开局弹窗期间不叠解析拷贝
        if (!methodChosen) return@LaunchedEffect
        // 代际令牌：本次选曲的解析只认这一代，旧代结果丢弃
        parseGeneration += 1
        val generation = parseGeneration
        mixerConfirmed = false
        mismatchKey = ""
        injectRetry = null
        // 切歌清上一首的 status（只在工坊所选歌来源下；
        // 存档来源的状态不被后台切歌清掉）
        if (sourceKind == Ui2SourceKind.SONG) {
            status = null
            statusError = false
        }
        parsed = null
        estimate = null
        parseError = null
        parseWarning = null
        soundOverrides = emptyMap()
        mutedVoices = emptySet()
        val target = song ?: return@LaunchedEffect
        val file = target.file
        if (file == null) {
            parseError = "该曲目没有本地文件，无法导出"
            return@LaunchedEffect
        }
        if (file.length() > CoreMidi.MAX_INPUT_BYTES) {
            parseError = "文件 ${file.length() / 1024 / 1024}MB 超过上限 " +
                "${CoreMidi.MAX_INPUT_BYTES / 1024 / 1024}MB，未解析"
            return@LaunchedEffect
        }
        // 解析前音符门：已知音符数超 30 万明示降级，
        // 不读文件不解析（同编辑器口径）
        if (target.noteCount >
            ParsedMidi.LEGACY_DUAL_PARSE_NOTE_LIMIT
        ) {
            parseError = "本曲 ${target.noteCount} 个音符，超过工坊上限 " +
                "${ParsedMidi.LEGACY_DUAL_PARSE_NOTE_LIMIT} 个，" +
                "工坊已降级不解析以避免解析/估算/预览" +
                "多份拷贝占满内存；播放不受影响"
            return@LaunchedEffect
        }
        try {
            val result = withContext(Dispatchers.Default) {
                parseWorkshopSong(
                    file.readBytes(), file.name,
                    knownNoteCount = target.noteCount,
                )
            }
            if (generation != parseGeneration) return@LaunchedEffect
            parsed = result.song
            parseWarning = result.warning
            if (result.warning != null) {
                status = "部分解析：${result.warning}"
                statusError = false
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Throwable) {
            // OOM 是 Error 不是 Exception，只 catch
            // Exception 会直接闪退
            if (generation != parseGeneration) return@LaunchedEffect
            parseError = "解析失败：" + wsFailureText(e)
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
            title = songExportTitle()
                .filter { it.code >= 0x20 && it.code != 0x7F }
                .trim().take(512).ifBlank { "音乐" },
            structureName = structureNameText
                .ifBlank { "mystructure:音乐" },
            layout = layout,
            side = sideValue.coerceIn(2, 2048),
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
            saveEncryption = effectiveSaveEncryption,
            bucketLineCap = bucketLineCap.coerceIn(10, 9000),
            towerOriginCustom = towerOriginCustom,
            towerX = towerXText.toIntOrNull()
                ?.coerceIn(-30_000_000, 30_000_000) ?: 0,
            towerY = towerYText.toIntOrNull()
                ?.coerceIn(-64, 319) ?: 10,
            towerZ = towerZText.toIntOrNull()
                ?.coerceIn(-30_000_000, 30_000_000) ?: 4,
            syntax = previewSyntax,
            // 恢复态 presetBlockId 绕过 init 白名单，
            // 组合期 optionsFor 必须回退不撞 require
            inventoryPreset = InventoryPreset.sanitized(
                enabled = presetEnabled,
                blockId = presetBlockId,
                slot = presetSlot,
                count = presetCount,
            ),
        )
    }

    fun currentReceiptFingerprint(done: Ui2Receipt): String =
        when (done.kind) {
            "archive-pack", "archive-inject" -> {
                val entry = selectedArchiveEntry
                val scanned = selectedArchiveScan
                if (entry == null || scanned == null) {
                    "missing"
                } else {
                    ui2ArchiveFingerprint(
                        inject = done.kind == "archive-inject",
                        entryPath = entry.dir.path,
                        outputName = archiveExportName(entry),
                        customCommand = currentCustomCommand(),
                        syntax = effectiveSyntax(
                            if (done.kind == "archive-inject") {
                                Ui2ExportKind.INJECT_FUNCTION
                            } else {
                                Ui2ExportKind.FUNCTION_PACK
                            },
                        ),
                        syntaxAutoDetect =
                            done.kind == "archive-inject" &&
                                commandStyle ==
                                CommandStyle.FOLLOW,
                        bucketLineCap = bucketLineCap,
                        scanned = scanned,
                        // 完成卡不区分是否带节拍表 zip；
                        // 该项只影响打包形式，当前无
                        // 对应开关状态可比，固定 false
                        // 会让带 zip 的卡假过期，故从
                        // 当前值回填生成时标记。
                        withBeatTableZip =
                            // 下标 11 = withBeatTableZip
                            // （10 为事件内容哈希，勿错位）
                            done.fingerprint
                                .split("\u001f")
                                .getOrNull(11) == "true",
                    )
                }
            }
            Ui2ExportKind.BATCH_INJECT_FUNCTION.name ->
                ui2BatchFingerprint(
                    kind = Ui2ExportKind.BATCH_INJECT_FUNCTION,
                    entries = batchSongs().map { item ->
                        "${item.id}\u001e${batchTitle(item)}" +
                            "\u001e" +
                            batchStoredCommand(item).orEmpty()
                    },
                    shared = optionsFor(16).copy(
                        syntax = effectiveSyntax(
                            Ui2ExportKind.BATCH_INJECT_FUNCTION,
                        ),
                        syntaxAutoDetect =
                            commandStyle == CommandStyle.FOLLOW,
                        // 与生成同口径 floor，防回执假过期
                        bucketLineCap =
                            maxOf(bucketLineCap, 4000),
                    ),
                    encryptionExplicit =
                        saveEncryptionExplicit,
                )
            "batch-tower" -> ui2BatchFingerprint(
                kind = Ui2ExportKind.INJECT,
                entries = batchSongs().map { item ->
                    "${item.id}\u001e${batchTitle(item)}\u001e"
                },
                shared = optionsFor(16).copy(
                    syntax = effectiveSyntax(
                        Ui2ExportKind.INJECT,
                    ),
                ),
                encryptionExplicit = saveEncryptionExplicit,
            )
            "batch-structure" -> ui2BatchFingerprint(
                kind = Ui2ExportKind.STRUCTURE,
                entries = batchSongs().map { item ->
                    "${item.id}\u001e${batchTitle(item)}\u001e"
                },
                shared = optionsFor(16).copy(
                    syntax = effectiveSyntax(
                        Ui2ExportKind.STRUCTURE,
                    ),
                ),
                encryptionExplicit = saveEncryptionExplicit,
            )
            else -> {
                val kind = Ui2ExportKind.entries
                    .firstOrNull { it.name == done.kind }
                if (kind == null) {
                    "missing"
                } else {
                    ui2ReceiptFingerprint(
                        kind = kind,
                        songId = song?.id.orEmpty(),
                        options = optionsFor(16).copy(
                            syntax = effectiveSyntax(kind),
                            syntaxAutoDetect =
                                commandStyle ==
                                    CommandStyle.FOLLOW &&
                                    (kind ==
                                        Ui2ExportKind.INJECT ||
                                        kind ==
                                        Ui2ExportKind
                                            .INJECT_FUNCTION),
                        ),
                        customCommand = currentCustomCommand(),
                        encryptionExplicit =
                            saveEncryptionExplicit,
                    )
                }
            }
        }
    val visibleReceiptStale = visibleReceipt?.let { done ->
        done.fingerprint.isNotEmpty() &&
            done.fingerprint != currentReceiptFingerprint(done)
    } ?: false

    LaunchedEffect(
        parsed, layout, previewSyntax, soundOverrides, mutedVoices,
        presetEnabled, presetBlockId, presetSlot, presetCount,
        layerEnabled, layerSound, applyMixer,
        if (applyMixer) mutedChannels else emptySet(),
        if (applyMixer) soloChannels else emptySet(),
        if (applyMixer) channelUserVolumes else emptyMap(),
        if (applyMixer) transpose else 0, song?.id,
        currentSong?.id, songExportTitle(), methodChosen,
    ) {
        // 方式未选定前不估算
        if (!methodChosen) {
            estimating = false
            return@LaunchedEffect
        }
        estimateGeneration += 1
        val generation = estimateGeneration
        val current = parsed
        if (current == null) {
            estimating = false
            estimate = null
            return@LaunchedEffect
        }
        estimating = true
        estimate = null
        try {
            // 防抖 200ms（同 iOS）：标题逐字/音量滑杆拖动曾每步
            // 触发整轮估算+样例+密度，后台叠排队；LaunchedEffect
            // 键变自动取消旧协程，只算最后一次。
            delay(200)
            // 单遍同源：估算/样例/密度共用同一批 effectiveNotes，
            // 自动边长只重算尺寸公式（旧流程最多六遍全曲变换）。
            val result = withContext(Dispatchers.Default) {
                MusicExporter.workshopPreview(
                    current, optionsFor(16), autoSideEnabled = true,
                )
            }
            if (generation != estimateGeneration) return@LaunchedEffect
            estimate = result.estimate
            side = result.side
            samples = result.samples
            density = result.density
            estimating = false
        } catch (e: CancellationException) {
            throw e
        } catch (e: Throwable) {
            if (generation != estimateGeneration) return@LaunchedEffect
            estimate = null
            estimating = false
            samples = emptyList()
            density = emptyList()
            status = "估算失败：" + wsFailureText(e)
            statusError = true
        }
    }


    /** 批量函数注入（06 多选）：勾选多首歌合并为
     *  一个函数行为包一次注入同一存档副本，共享
     *  调度；每首各自曲名/指令名，任一首失败
     *  整批不发布。 */
    fun startBatchExport(saveFile: File): Boolean {
        // 生成前强制重读：曲库改的名以 prefs 为准，
        // 不拿工坊内存旧名批量注入
        refreshTrackCommandsFromPrefs()
        val items = batchSongs()
        if (items.size < 2) {
            status = "批量函数注入至少勾选 2 首歌"
            statusError = true
            return false
        }
        batchWarning()?.let { warning ->
            if ("重复" in warning || "保留名" in warning ||
                ("指令名" in warning && "文件" !in warning)
            ) {
                status = warning
                statusError = true
                return false
            }
        }
        // 与目标存档已有外来函数重名拦下，改名后
        // 才能注入；自有旧包重复注入替换不拦
        val existingInSave =
            ui2ExistingFunctionsInZip(saveFile).first
        for (item in items) {
            commandDuplicateError(
                batchStoredCommand(item),
                selfSongId = item.id,
                existing = existingInSave,
            )?.let {
                status = "《${batchTitle(item)}》$it"
                statusError = true
                return false
            }
        }
        if (exporting) return false
        val kind = Ui2ExportKind.BATCH_INJECT_FUNCTION
        val mm = mismatch(kind)
        val key = kind.name + ":" + effectiveSyntax(kind).name
        if (mm != null && mismatchKey != key) {
            mismatchKey = key
            status = "警告：$mm。不会强制改你的选择；" +
                "再点一次按所选语法继续，或回 02 换语法"
            statusError = false
            return false
        }
        val titles = items.map { batchTitle(it) }
        val customs = items.map {
            batchStoredCommand(it)?.takeIf { c -> c.isNotBlank() }
        }
        val eff = effectiveSyntax(kind)
        // 批量文件预算：每桶至少 4000 行防多文件
        // 卡网易加载资源（真机 5 首卡死）
        val cap = maxOf(bucketLineCap, 4000)
        val totalFiles = batchTotalFiles()
        val sourceKey = "batch:" +
            items.joinToString(",") { it.id }
        val fingerprint = ui2BatchFingerprint(
            kind = kind,
            entries = items.mapIndexed { index, item ->
                "${item.id}\u001e${titles[index]}" +
                    "\u001e${customs[index].orEmpty()}"
            },
            shared = optionsFor(16).copy(
                syntax = eff,
                syntaxAutoDetect =
                    commandStyle == CommandStyle.FOLLOW,
                bucketLineCap = cap,
            ),
            encryptionExplicit = saveEncryptionExplicit,
        )
        exporting = true
        progress = 0f
        stage = "批量函数注入准备…"
        status = null
        exportJob = Ui2WorkshopExportStore.scope.launch {
            var pendingFile: File? = null
            try {
                val out = withContext(Dispatchers.Default) {
                    val dir = File(context.cacheDir, "exports")
                        .apply { mkdirs() }
                    val base = MusicExporter
                        .sanitizeFileBase(
                            saveFile.nameWithoutExtension,
                            "存档",
                        )
                    val target = File.createTempFile(
                        "ws-batch-",
                        "-$base-批量注入函数.zip", dir,
                    )
                    pendingFile = target
                    // 先解析全部并组装合并输入，base
                    // 重复/owner 撞号在注入前拦截，
                    // 不再逐首链式重 zip。
                    val inputs = items.mapIndexed {
                            index, item ->
                        val file = item.file
                            ?: throw IllegalArgumentException(
                                "《${titles[index]}》没有本地文件",
                            )
                        if (file.length() >
                            CoreMidi.MAX_INPUT_BYTES
                        ) {
                            throw IllegalArgumentException(
                                "《${titles[index]}》文件超过上限",
                            )
                        }
                        stage = "批量函数注入 " +
                            "${index + 1}/${items.size}" +
                            "《${titles[index]}》解析中…"
                        progress = index.toFloat() /
                            items.size * 0.5f
                        val parsedSong = parseWorkshopSong(
                            file.readBytes(), file.name,
                            knownNoteCount = item.noteCount,
                        ).song
                        val opts = optionsFor(16).copy(
                            title = titles[index],
                            mutedChannels = emptySet(),
                            soundOverrides = emptyMap(),
                            transpose = 0,
                            channelVolumes = emptyMap(),
                            layerEnabled = false,
                            syntax = eff,
                            bucketLineCap = cap,
                        )
                        val (events, dropped) = MusicExporter
                            .functionEventsWithStats(
                                parsedSong, opts,
                            )
                        if (events.isEmpty()) {
                            throw IllegalArgumentException(
                                "《${titles[index]}》没有可生成的音符",
                            )
                        }
                        val result = McPlaysoundScan
                            .songResult(
                                titles[index], events,
                                originalDurationTicks =
                                    if (parsedSong.durationSec > 0) {
                                        5 + kotlin.math.round(
                                            parsedSong.durationSec *
                                                20.0 / opts.speed,
                                        ).toInt()
                                    } else {
                                        0
                                    },
                            ).copy(droppedZeroVolume = dropped)
                        McPlaysoundScan.BatchSongInput(
                            result = result,
                            outputName = titles[index],
                            displayName = titles[index],
                            customCommandName = customs[index],
                        )
                    }
                    val previewBases = inputs.map { input ->
                        McPlaysoundScan.previewBase(
                            input.result, input.outputName,
                            eff, input.customCommandName,
                        )
                    }
                    McPlaysoundScan.batchBaseError(
                        previewBases, titles,
                    )?.let {
                        throw IllegalArgumentException(it)
                    }
                    stage = "批量函数注入：${items.size} 首" +
                        "合并单包注入中…"
                    progress = 0.5f
                    val injected = McPlaysoundScan
                        .injectBatchFunctionIntoSaveZip(
                            saveFile, target, inputs,
                            syntax = eff,
                            syntaxAutoDetect =
                                commandStyle ==
                                CommandStyle.FOLLOW,
                            bucketLineCap = cap,
                        )
                    progress = 1f
                    target to injected
                }
                val injected = out.second
                val fileName = MusicExporter
                    .sanitizeFileBase(
                        saveFile.nameWithoutExtension, "存档",
                    ) + "-批量注入函数-" +
                    if (injected.syntax ==
                        CommandSyntax.INTERNATIONAL
                    ) {
                        "国际新语法"
                    } else {
                        "网易旧语法"
                    } + ".zip"
                val commands = injected.songs.map {
                    it.playCommand
                }
                val songLines = injected.songs
                    .mapIndexed { index, song ->
                        "《${titles[index]}》${song.playCommand}" +
                            "（${song.noteCount} 音 · " +
                            "${song.bucketCount} 桶）"
                    }
                val allWarnings = injected.warnings +
                    injected.songs.flatMapIndexed {
                            index, song ->
                        song.warnings.map {
                            "《${titles[index]}》$it"
                        }
                    }
                val detail = "批量函数注入完成：${items.size} 首" +
                    "合并为一个函数行为包 " +
                    "mcw_${injected.batchBase}（共享调度），" +
                    "共 ${injected.totalNotes} 音 · " +
                    "${injected.totalBuckets} 桶 · " +
                    "约 $totalFiles 个文件。" +
                    songLines.joinToString("、") +
                    "。进世界分别输入 " +
                    commands.joinToString("、") +
                    " 播放，原存档不动。" +
                    receiptWarningText(allWarnings)
                receipt = Ui2Receipt(
                    sourceKey,
                    "${items.size} 首歌批量注入",
                    fileName,
                    commands.firstOrNull(),
                    detail,
                    sourceLabel = "批量函数注入 · " +
                        titles.joinToString("、"),
                    sizeText = "共 ${out.first.length() / 1024} KB",
                    headline = "批量函数注入完成，已导出存档副本",
                    method = "批量函数注入（合并单包共享调度）",
                    inGame = "进副本世界分别输入 " +
                        commands.joinToString("、") +
                        " 播放，活动栏显示各自曲名；" +
                        "原存档不动",
                    exportedWhat = "已导出存档副本：$fileName",
                    injectedWhat = "一个合并函数行为包 " +
                        "mcw_${injected.batchBase}（" +
                        songLines.joinToString("、") +
                        "；共 ${injected.totalNotes} 音 · " +
                        "${injected.totalBuckets} 桶，" +
                        "双写注册+命令开关）",
                    form = "批量函数注入存档副本 zip" +
                        "（${items.size} 首合并单包）",
                    location = "无塔：合并函数行为包注入，" +
                        "不占世界坐标",
                    encryption = injected.encryptionNote +
                        "；全程未实际加密/解密，db " +
                        "跟随原存档",
                    kind = kind.name,
                    fingerprint = fingerprint,
                )
                retainExport(out.first, fileName, sourceKey)
                pendingFile = null
                status = detail
                statusError = false
                handOffExport(out.first, fileName)
            } catch (e: CancellationException) {
                pendingFile?.delete()
                throw e
            } catch (e: Throwable) {
                pendingFile?.delete()
                status = "批量函数注入失败：" +
                    wsFailureText(e) +
                    "（整批未发布，原存档不动）"
                statusError = true
            } finally {
                exporting = false
                exportJob = null
            }
        }
        return true
    }

    /** 塔批量注入：勾多首一次注入同一存档副本，
     * 每首结构名按曲名派生且唯一、坐标沿 X 错开、
     * 背包结构方块逐首错格；任一失败整批不发布。 */
    fun startBatchTowerExport(saveFile: File): Boolean {
        val items = batchSongs()
        if (items.size < 2) {
            status = "塔批量注入至少勾选 2 首歌"
            statusError = true
            return false
        }
        MusicExporter.structureNameError(
            structureNameText,
        )?.let {
            status = it
            statusError = true
            return false
        }
        if (presetEnabled && items.size > 36) {
            status = "塔批量预置格位超限：${items.size} 首" +
                "超过背包 36 格，每首一个预置方块" +
                "放不下；减少勾选或关背包预置再注入。"
            statusError = true
            return false
        }
        if (exporting) return false
        val kind = Ui2ExportKind.INJECT
        val mm = mismatch(kind)
        val key = kind.name + ":tower-batch:" +
            effectiveSyntax(kind).name
        if (mm != null && mismatchKey != key) {
            mismatchKey = key
            status = "警告：$mm。不会强制改你的选择；" +
                "再点一次按所选语法继续，或回 02 换语法"
            statusError = false
            return false
        }
        val titles = items.map { batchTitle(it) }
        val eff = effectiveSyntax(kind)
        val tag = if (eff == CommandSyntax.INTERNATIONAL) {
            "国际新语法"
        } else {
            "网易旧语法"
        }
        val sourceKey = "batch-tower:" +
            items.joinToString(",") { it.id }
        val fingerprint = ui2BatchFingerprint(
            kind = kind,
            entries = items.mapIndexed { index, item ->
                "${item.id}\u001e${titles[index]}\u001e"
            },
            shared = optionsFor(16).copy(syntax = eff),
            encryptionExplicit = saveEncryptionExplicit,
        )
        exporting = true
        progress = 0f
        stage = "塔批量注入准备…"
        status = null
        exportJob = Ui2WorkshopExportStore.scope.launch {
            var pendingFile: File? = null
            val temps = mutableListOf<File>()
            try {
                val out = withContext(Dispatchers.Default) {
                    val dir = File(context.cacheDir, "exports")
                        .apply { mkdirs() }
                    val base = MusicExporter.sanitizeFileBase(
                        saveFile.nameWithoutExtension, "存档",
                    )
                    val target = File.createTempFile(
                        "ws-tower-batch-",
                        "-$base-塔批量注入.zip", dir,
                    )
                    pendingFile = target
                    var currentSave = saveFile
                    val usedNames = mutableSetOf<String>()
                    val lines = mutableListOf<String>()
                    var cursorX: Int? = null
                    // 格位逐首错格：基格起按序取背包
                    // 空位，全批不同格；扫不到占用
                    // 明示按顺序分配。
                    val presetBase = optionsFor(16)
                        .inventoryPreset
                    val occupied = if (presetBase.enabled) {
                        MusicExporter
                            .saveInventoryOccupiedSlots(saveFile)
                    } else {
                        emptySet()
                    }
                    if (presetBase.enabled &&
                        occupied == null
                    ) {
                        lines += "背包占用没扫出来，预置" +
                            "格位按基格顺序分配（可能覆盖" +
                            "原有物品）"
                    }
                    val presetSlots = if (presetBase.enabled) {
                        MusicExporter.batchPresetSlots(
                            presetBase.slot, items.size,
                            occupied ?: emptySet(),
                        )
                    } else {
                        List(items.size) { -1 }
                    }
                    items.forEachIndexed { index, item ->
                        val file = item.file
                            ?: throw IllegalArgumentException(
                                "《${titles[index]}》没有本地文件",
                            )
                        stage = "塔批量注入 " +
                            "${index + 1}/${items.size}" +
                            "《${titles[index]}》解析中…"
                        progress = index.toFloat() / items.size
                        val parsedSong = parseWorkshopSong(
                            file.readBytes(), file.name,
                            knownNoteCount = item.noteCount,
                        ).song
                        val baseOpts = optionsFor(16).copy(
                            title = titles[index],
                            mutedChannels = emptySet(),
                            soundOverrides = emptyMap(),
                            transpose = 0,
                            channelVolumes = emptyMap(),
                            layerEnabled = false,
                            syntax = eff,
                            syntaxAutoDetect =
                                commandStyle ==
                                    CommandStyle.FOLLOW,
                        )
                        var sName = MusicExporter
                            .effectiveStructureName(baseOpts)
                        var sSuffix = 2
                        while (MusicExporter
                                .normalizedNameKey(sName) in
                            usedNames
                        ) {
                            sName = MusicExporter
                                .effectiveStructureName(baseOpts) +
                                "-$sSuffix"
                            sSuffix++
                        }
                        usedNames += MusicExporter
                            .normalizedNameKey(sName)
                        val est = MusicExporter.estimate(
                            parsedSong, baseOpts,
                        )
                        if (est.overLimit) {
                            throw IllegalArgumentException(
                                "《${titles[index]}》" +
                                    (est.overLimitReason
                                        ?: "导出超限"),
                            )
                        }
                        if (est.events <= 0) {
                            throw IllegalArgumentException(
                                "《${titles[index]}》" +
                                    "没有可导出的命令",
                            )
                        }
                        val origin0 = baseOpts.towerOrigin(
                            est.sizeX,
                        )
                        val originX = cursorX ?: origin0.first
                        cursorX = originX + est.sizeX + 16
                        val preset = baseOpts.inventoryPreset
                        val slot = presetSlots[index]
                        val opts = baseOpts.copy(
                            structureName = sName,
                            towerOriginCustom = true,
                            towerX = originX,
                            towerY = origin0.second,
                            towerZ = origin0.third,
                            inventoryPreset = preset.copy(
                                structureName = "",
                                slot = if (slot >= 0) {
                                    slot
                                } else {
                                    preset.slot
                                },
                            ),
                        )
                        val isLast = index == items.lastIndex
                        val stepOut = if (isLast) {
                            target
                        } else {
                            File.createTempFile(
                                "ws-tower-step-", ".zip", dir,
                            ).also { temps += it }
                        }
                        stage = "塔批量注入 " +
                            "${index + 1}/${items.size}" +
                            "《${titles[index]}》注入中…"
                        MusicExporter.injectIntoSaveZipToFile(
                            currentSave, stepOut, parsedSong,
                            opts,
                            { fraction, _ ->
                                progress = (index + fraction) /
                                    items.size
                            },
                            {
                                if (exportJob?.isCancelled ==
                                    true
                                ) {
                                    throw CancellationException(
                                        "导出已取消",
                                    )
                                }
                            },
                            saveEncryptionAutoFollow =
                                !saveEncryptionExplicit,
                        )
                        lines += "《${titles[index]}》结构名 " +
                            "$sName，坐标 X $originX " +
                            "Y ${origin0.second} " +
                            "Z ${origin0.third}，" +
                            if (slot >= 0) {
                                "背包预置第 ${slot + 1} 格"
                            } else {
                                "未开启背包预置"
                            }
                        currentSave = stepOut
                        progress =
                            (index + 1).toFloat() / items.size
                    }
                    target to lines.toList()
                }
                val fileName = MusicExporter.sanitizeFileBase(
                    saveFile.nameWithoutExtension, "存档",
                ) + "-塔批量注入-$tag.zip"
                val detail = "塔批量注入完成：${items.size} 首" +
                    "一次注入同一存档副本。" +
                    out.second.joinToString("；") +
                    "。进游戏用各自结构方块在对应坐标" +
                    "加载，加载前确认占地无建筑，原存档不动。"
                receipt = Ui2Receipt(
                    sourceKey,
                    "${items.size} 首歌塔批量注入",
                    fileName,
                    null,
                    detail,
                    sourceLabel = "塔批量注入 · " +
                        items.joinToString("、") {
                            batchTitle(it)
                        },
                    sizeText = "共 ${out.first.length() / 1024} KB",
                    headline = "塔批量注入完成，已导出存档副本",
                    method = "塔批量注入",
                    inGame = "进副本世界用各自结构方块" +
                        "按回执坐标逐个加载；原存档不动",
                    exportedWhat = "已导出存档副本：$fileName",
                    injectedWhat = "${items.size} 座命令方块塔" +
                        "（结构名逐首唯一、坐标错开、" +
                        "预置格位逐首错格）",
                    form = "塔批量注入存档副本 zip" +
                        "（${items.size} 首）",
                    location = out.second.joinToString("；"),
                    encryption = "跟随原存档/显式选择",
                    kind = "batch-tower",
                    fingerprint = fingerprint,
                )
                retainExport(out.first, fileName, sourceKey)
                pendingFile = null
                status = detail
                statusError = false
                handOffExport(out.first, fileName)
            } catch (e: CancellationException) {
                pendingFile?.delete()
                throw e
            } catch (e: Throwable) {
                pendingFile?.delete()
                status = "塔批量注入失败：" +
                    wsFailureText(e) +
                    "（整批未发布，原存档不动）"
                statusError = true
            } finally {
                temps.forEach { it.delete() }
                exporting = false
                exportJob = null
            }
        }
        return true
    }

    /** 批量结构导出（27.8.27）：01 勾选多首，
     * 每首独立 .mcstructure 打包一个 zip，共勾选
     * 首数个文件；任一首失败整批不发布。结构方块
     * 一次加载一个结构，进游戏逐个加载。 */
    fun startBatchStructureExport(): Boolean {
        val items = batchSongs()
        if (items.size < 2) {
            status = "批量结构至少勾选 2 首歌"
            statusError = true
            return false
        }
        MusicExporter.structureNameError(
            structureNameText,
        )?.let {
            status = it
            statusError = true
            return false
        }
        if (exporting) return false
        val kind = Ui2ExportKind.STRUCTURE
        val mm = mismatch(kind)
        val key = kind.name + ":batch:" +
            effectiveSyntax(kind).name
        if (mm != null && mismatchKey != key) {
            mismatchKey = key
            status = "警告：$mm。不会强制改你的选择；" +
                "再点一次按所选语法继续，或回 02 换语法"
            statusError = false
            return false
        }
        val titles = items.map { batchTitle(it) }
        val eff = effectiveSyntax(kind)
        val tag = if (eff ==
            CommandSyntax.INTERNATIONAL
        ) {
            "国际新语法"
        } else {
            "网易旧语法"
        }
        val fileName = "批量结构-${items.size}首-$tag.zip"
        val sourceKey = "batch-structure:" +
            items.joinToString(",") { it.id }
        val fingerprint = ui2BatchFingerprint(
            kind = kind,
            entries = items.mapIndexed { index, item ->
                "${item.id}\u001e${titles[index]}\u001e"
            },
            shared = optionsFor(16).copy(syntax = eff),
            encryptionExplicit = saveEncryptionExplicit,
        )
        exporting = true
        progress = 0f
        stage = "批量结构准备…"
        status = null
        exportJob = Ui2WorkshopExportStore.scope.launch {
            var pendingFile: File? = null
            try {
                val out = withContext(Dispatchers.Default) {
                    val dir = File(
                        context.cacheDir, "exports",
                    ).apply { mkdirs() }
                    val target = File.createTempFile(
                        "ws-batch-structure-",
                        "-$fileName", dir,
                    )
                    pendingFile = target
                    val entries =
                        mutableListOf<Pair<String, ByteArray>>()
                    val usedNames = mutableSetOf<String>()
                    val usedStructureNames = mutableSetOf<String>()
                    var totalBlocks = 0
                    val structSizes = mutableListOf<String>()
                    val structNames = mutableListOf<String>()
                    var totalEvents = 0
                    items.forEachIndexed { index, item ->
                        val file = item.file
                            ?: throw IllegalArgumentException(
                                "《${titles[index]}》" +
                                    "没有本地文件",
                            )
                        if (file.length() >
                            CoreMidi.MAX_INPUT_BYTES
                        ) {
                            throw IllegalArgumentException(
                                "《${titles[index]}》" +
                                    "文件超过上限",
                            )
                        }
                        stage = "批量结构 " +
                            "${index + 1}/${items.size}" +
                            "《${titles[index]}》解析中…"
                        progress =
                            index.toFloat() / items.size
                        val parsedSong =
                            parseWorkshopSong(
                                file.readBytes(), file.name,
                                knownNoteCount = item.noteCount,
                            ).song
                        val baseOpts = optionsFor(16).copy(
                            title = titles[index],
                            mutedChannels = emptySet(),
                            soundOverrides = emptyMap(),
                            transpose = 0,
                            channelVolumes = emptyMap(),
                            layerEnabled = false,
                            syntax = eff,
                        )
                        var sName = MusicExporter
                            .effectiveStructureName(baseOpts)
                        var sSuffix = 2
                        while (MusicExporter
                                .normalizedNameKey(sName) in
                            usedStructureNames
                        ) {
                            sName = MusicExporter
                                .effectiveStructureName(baseOpts) +
                                "-$sSuffix"
                            sSuffix++
                        }
                        usedStructureNames += MusicExporter
                            .normalizedNameKey(sName)
                        structNames +=
                            "《${titles[index]}》$sName"
                        val opts = baseOpts.copy(
                            structureName = sName,
                            inventoryPreset = baseOpts
                                .inventoryPreset.copy(
                                    structureName = "",
                                ),
                        )
                        val est = MusicExporter.estimate(
                            parsedSong, opts,
                        )
                        if (est.overLimit) {
                            throw IllegalArgumentException(
                                "《${titles[index]}》" +
                                    (est.overLimitReason
                                        ?: "导出超限"),
                            )
                        }
                        if (est.events <= 0) {
                            throw IllegalArgumentException(
                                "《${titles[index]}》" +
                                    "没有可导出的命令",
                            )
                        }
                        stage = "批量结构 " +
                            "${index + 1}/${items.size}" +
                            "《${titles[index]}》生成中…"
                        val bytes =
                            MusicExporter.buildStructure(
                                parsedSong, opts,
                                { fraction, _ ->
                                    progress =
                                        (index + fraction) /
                                            items.size
                                },
                                {
                                    if (exportJob
                                            ?.isCancelled == true
                                    ) {
                                        throw CancellationException(
                                            "导出已取消",
                                        )
                                    }
                                },
                            )
                        val stem = MusicExporter
                            .sanitizeFileBase(
                                titles[index], "音乐",
                            ) + "-$tag"
                        var name = "$stem.mcstructure"
                        var suffix = 2
                        while (MusicExporter
                                .normalizedNameKey(name) in
                            usedNames
                        ) {
                            name =
                                "$stem-$suffix.mcstructure"
                            suffix++
                        }
                        usedNames += MusicExporter
                            .normalizedNameKey(name)
                        entries += name to bytes
                        totalBlocks += est.blocks
                        structSizes += titles[index] +
                            " " + est.sizeX + "×" +
                            est.sizeY + "×" + est.sizeZ
                        totalEvents += est.events
                    }
                    stage = "打包 ${entries.size} 个结构文件…"
                    val zipBytes =
                        java.io.ByteArrayOutputStream()
                            .also { buffer ->
                                java.util.zip.ZipOutputStream(
                                    buffer,
                                ).use { zip ->
                                    for ((name, bytes)
                                        in entries) {
                                        zip.putNextEntry(
                                            java.util.zip
                                                .ZipEntry(name),
                                        )
                                        zip.write(bytes)
                                        zip.closeEntry()
                                    }
                                }
                            }.toByteArray()
                    val receipt =
                        MusicExporter.writeAtomically(
                            target, zipBytes,
                        )
                    // 回读校验：zip 条目数/文件名/内容
                    // 与生成一致才发布。
                    java.util.zip.ZipFile(target)
                        .use { zip ->
                            val metas =
                                zip.entries().toList()
                            require(
                                metas.size == entries.size,
                            ) {
                                "批量结构回读校验失败：" +
                                    "文件数不一致"
                            }
                            for ((meta, entry)
                                in metas.zip(entries)) {
                                require(
                                    meta.name == entry.first,
                                ) {
                                    "批量结构回读校验失败：" +
                                        "文件名不一致"
                                }
                                val data = zip
                                    .getInputStream(meta)
                                    .use { it.readBytes() }
                                require(
                                    data.contentEquals(
                                        entry.second,
                                    ),
                                ) {
                                    "批量结构回读校验失败：" +
                                        "${meta.name} " +
                                        "内容不一致"
                                }
                            }
                        }
                    Triple(
                        target,
                        entries.map { it.first },
                        Triple(
                            totalBlocks, totalEvents,
                            Triple(
                                receipt,
                                structSizes.toList(),
                                structNames.toList(),
                            ),
                        ),
                    )
                }
                val names = out.second
                val detail = "批量结构导出完成：" +
                    "${items.size} 首共 ${names.size} 个" +
                    "结构文件（${names.joinToString("、")}），" +
                    "${out.third.first} 块 · " +
                    "${out.third.second} 命令 · " +
                    "${out.first.length() / 1024} KB · " +
                    "SHA ${out.third.third.first.shortSha}，" +
                    "结构名 " +
                    out.third.third.third.joinToString("、") +
                    "。" +
                    "（已回读校验，未注入存档）。" +
                    "解压后逐个用" +
                    "结构方块加载进存档（一个结构" +
                    "方块一次加载一个结构）。"
                receipt = Ui2Receipt(
                    sourceKey,
                    "${items.size} 首歌批量结构",
                    fileName,
                    null,
                    detail,
                    sourceLabel = "批量结构 · " +
                        titles.joinToString("、"),
                    sizeText = "共 ${names.size} 个文件 · " +
                        "${out.first.length() / 1024} KB",
                    headline = "批量结构导出完成，未注入存档",
                    method = "批量导出结构文件" +
                        "（每首独立 .mcstructure 打包 zip）",
                    inGame = "解压 zip 后逐个用结构方块" +
                        "加载每个 .mcstructure，" +
                        "按按钮播放各自曲目",
                    exportedWhat = "结构批量包：$fileName" +
                        "（内含 ${names.size} 个 " +
                        ".mcstructure）",
                    injectedWhat = "未注入存档",
                    form = "批量结构 zip（内含 " +
                        "${names.size} 个 .mcstructure）",
                    location = "无固定世界坐标：结构" +
                        "靠结构方块加载时定位；结构名 " +
                        out.third.third.third
                            .joinToString("、") +
                        "；占地尺寸 " +
                        out.third.third.second
                            .joinToString("、"),
                    encryption = "结构文件无 db：" +
                        "进来/出去均无 db，未加密/" +
                        "解密操作",
                    kind = "batch-structure",
                    fingerprint = fingerprint,
                )
                retainExport(out.first, fileName, sourceKey)
                pendingFile = null
                progress = 1f
                status = detail
                statusError = false
                handOffExport(out.first, fileName)
            } catch (e: CancellationException) {
                pendingFile?.delete()
                status = "导出已取消"
                statusError = false
            } catch (e: Throwable) {
                pendingFile?.delete()
                status = "批量结构导出失败：" +
                    wsFailureText(e) +
                    "（整批未发布）"
                statusError = true
            } finally {
                exporting = false
                exportJob = null
            }
        }
        return true
    }

    fun startExport(kind: Ui2ExportKind, saveFile: File? = null): Boolean {
        if (sourceKind != Ui2SourceKind.SONG) {
            status = "当前来源是存档已有音乐，" +
                "工坊所选歌的导出已停用；切回工坊所选歌再导"
            statusError = true
            return false
        }
        val current = parsed ?: run {
            status = "先选一首曲目并等解析完成"
            statusError = true
            return false
        }
        if (exporting) return false
        // 生成前强制重读：同曲去曲库改名回工坊，
        // 以 prefs 新名为准，不拿内存旧名生成
        refreshTrackCommandsFromPrefs()
        if ((kind == Ui2ExportKind.FUNCTION_PACK ||
                kind == Ui2ExportKind.INJECT_FUNCTION) &&
            currentCommandError() != null
        ) {
            status = currentCommandError()
            statusError = true
            return false
        }
        val customCommand = currentCustomCommand()
        // 与目标存档已有外来函数重名：选档后/重试
        // 都拦，改名后才能注入（确认弹窗同步禁用）；
        // 自有旧包重复注入替换不拦
        if (kind == Ui2ExportKind.INJECT_FUNCTION &&
            saveFile != null
        ) {
            commandDuplicateError(
                customCommand,
                selfSongId = song?.id,
                existing =
                    ui2ExistingFunctionsInZip(saveFile).first,
            )?.let {
                status = it
                statusError = true
                return false
            }
        }
        if (kind == Ui2ExportKind.STRUCTURE ||
            kind == Ui2ExportKind.INJECT ||
            kind == Ui2ExportKind.FLAT_ZIP ||
            kind == Ui2ExportKind.MCWORLD
        ) {
            MusicExporter.structureNameError(
                structureNameText,
            )?.let {
                status = it
                statusError = true
                return false
            }
        }
        if (estimating || (estimate?.events ?: 0) <= 0) {
            status = if (estimating) {
                "正在按当前设置估算，稍等完成再导出"
            } else {
                "当前设置没有可导出的命令：检查声部是否全关了"
            }
            statusError = true
            return false
        }
        // 函数类不受塔布局上限拦截（与 iOS 同口径）
        if (estimate?.overLimit == true &&
            kind != Ui2ExportKind.FUNCTION_PACK &&
            kind != Ui2ExportKind.INJECT_FUNCTION
        ) {
            status = "导出超限：${estimate?.overLimitReason}，" +
                "关多音色叠加、静音部分声部或换布局再导"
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
                zeroVol > 0 || transpose != 0)
        ) {
            mixerConfirmed = true
            status = "警告：混音台带入中（静音 ${mutedChannels.size} 轨、" +
                "独奏 ${soloChannels.size} 轨、音量归零 $zeroVol 轨、" +
                "移调 $transpose 半音），导出会缺声部或整首变调。" +
                "再点一次确认，或关带入"
            statusError = false
            return false
        }
        val rawTitle = songExportTitle().ifBlank { "音乐" }
        val title = MusicExporter.sanitizeFileBase(
            rawTitle, "音乐",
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
            Ui2ExportKind.FUNCTION_PACK ->
                (customCommand ?: McPlaysoundScan
                    .sanitizeOutputName(rawTitle, "playsound")) +
                    ".mcpack"
            Ui2ExportKind.INJECT_FUNCTION ->
                MusicExporter.sanitizeFileBase(
                    saveFile?.nameWithoutExtension ?: title, "存档",
                ) + "-注入函数-$tag.zip"
            Ui2ExportKind.BATCH_INJECT_FUNCTION ->
                MusicExporter.sanitizeFileBase(
                    saveFile?.nameWithoutExtension ?: title, "存档",
                ) + "-批量注入函数-$tag.zip"
        }
        val options = optionsFor(side).copy(
            syntax = eff,
            syntaxAutoDetect = commandStyle == CommandStyle.FOLLOW &&
                (kind == Ui2ExportKind.INJECT ||
                    kind == Ui2ExportKind.INJECT_FUNCTION),
        )
        val expectedEstimate = estimate
        val fingerprint = ui2ReceiptFingerprint(
            kind = kind,
            songId = song?.id.orEmpty(),
            options = options,
            customCommand = customCommand,
            encryptionExplicit = saveEncryptionExplicit,
        )
        // 导出归属来源在启动时定死：导出途中切歌/改名，
        // 完成回执与再次保存仍绑启动那一份。
        val exportSourceKey = songSourceKey()
        exporting = true
        progress = 0f
        stage = "准备导出…"
        status = null
        exportJob = Ui2WorkshopExportStore.scope.launch {
            var pendingFile: File? = null
            try {
                val cacheDir = File(context.cacheDir, "exports")
                    .apply { mkdirs() }
                val cacheFile = File.createTempFile(
                    "ws-export-", "-" + fileName, cacheDir,
                )
                pendingFile = cacheFile
                require(
                    cacheFile.canonicalFile.parentFile ==
                        cacheDir.canonicalFile,
                ) { "导出文件名不合法" }
                var injectNote: String? = null
                var fileReceipt: MusicExporter.FileReceipt? = null
                var actualFileName = fileName
                var actualPlayCommand: String? = null
                var growthKB: Long? = null
                var exportForm = kind.label
                var exportLocation = "未记录"
                var exportEncryption = "未记录"
                withContext(Dispatchers.Default) {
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
                    // 预览/导出同源复核：按导出 options 重估算，
                    // 与界面估算块数/命令数不一致说明设置已变，
                    // 放弃本次导出让用户按新预览确认，不偷偷换口径
                    val actual = MusicExporter.estimate(current, options)
                    val functionKind =
                        kind == Ui2ExportKind.FUNCTION_PACK ||
                            kind == Ui2ExportKind.INJECT_FUNCTION
                    require(
                        actual.blocks == expectedEstimate?.blocks &&
                            actual.events == expectedEstimate.events &&
                            actual.sizeX == expectedEstimate.sizeX &&
                            actual.sizeY == expectedEstimate.sizeY &&
                            actual.sizeZ == expectedEstimate.sizeZ &&
                            (functionKind || !actual.overLimit),
                    ) {
                        "设置已变化（预览 ${expectedEstimate?.blocks} 块" +
                            " → 实际 ${actual.blocks} 块），" +
                            "请等估算刷新后重新导出"
                    }
                    when (kind) {
                        Ui2ExportKind.MCWORLD -> {
                            val bytes = MusicExporter.buildMcWorld(
                                current, options, levelDat(),
                                onProgress, checkCancelled,
                            )
                            fileReceipt = MusicExporter.writeAtomically(
                                cacheFile, bytes, checkCancelled,
                            )
                        }
                        Ui2ExportKind.FLAT_ZIP -> {
                            val bytes = MusicExporter.buildFlatWorldZip(
                                current, options, levelDat(),
                                onProgress, checkCancelled,
                            )
                            fileReceipt = MusicExporter.writeAtomically(
                                cacheFile, bytes, checkCancelled,
                            )
                        }
                        Ui2ExportKind.STRUCTURE -> {
                            val bytes = MusicExporter.buildStructure(
                                current, options, onProgress, checkCancelled,
                            )
                            fileReceipt = MusicExporter.writeAtomically(
                                cacheFile, bytes, checkCancelled,
                            )
                        }
                        Ui2ExportKind.FUNCTION_PACK -> {
                            val (fnEvents, fnDropped) =
                                MusicExporter
                                    .functionEventsWithStats(
                                        current, options,
                                    )
                            val result = McPlaysoundScan
                                .songResult(
                                    rawTitle, fnEvents,
                                    // 原曲时长不截尾
                                    originalDurationTicks =
                                        if (current.durationSec > 0) {
                                            5 + kotlin.math.round(
                                                current.durationSec *
                                                    20.0 /
                                                    options.speed,
                                            ).toInt()
                                        } else {
                                            0
                                        },
                                )
                                .copy(
                                    droppedZeroVolume =
                                        fnDropped,
                                )
                            val (packFiles, packReceipt) =
                                McPlaysoundScan
                                    .makeExportFilesWithReceipt(
                                        result, rawTitle, eff,
                                        displayName = rawTitle,
                                        customCommandName =
                                            customCommand,
                                        bucketLineCap =
                                            bucketLineCap,
                                    )
                            val bytes = packFiles[0].bytes
                            fileReceipt = MusicExporter.writeAtomically(
                                cacheFile, bytes, checkCancelled,
                            )
                            actualFileName =
                                "${packReceipt.base}.mcpack"
                            actualPlayCommand =
                                "/function ${packReceipt.base}"
                            injectNote = "已生成函数行为包" +
                                "（自检回读通过，$tag，" +
                                "${packReceipt.noteCount} 音），" +
                                "进游戏导入并在世界行为包里" +
                                "启用，输入 " +
                                "/function ${packReceipt.base}" +
                                " 播放，停止加 _stop" +
                                receiptWarningText(
                                    packReceipt.warnings,
                                )
                        }
                        Ui2ExportKind.INJECT_FUNCTION -> {
                            val save = saveFile
                                ?: throw IllegalArgumentException("没有选存档")
                            require(save.isFile && save.canRead()) {
                                "存档不存在或不可读"
                            }
                            val (fnEvents, fnDropped) =
                                MusicExporter
                                    .functionEventsWithStats(
                                        current, options,
                                    )
                            val result = McPlaysoundScan
                                .songResult(
                                    rawTitle, fnEvents,
                                    // 原曲时长不截尾
                                    originalDurationTicks =
                                        if (current.durationSec > 0) {
                                            5 + kotlin.math.round(
                                                current.durationSec *
                                                    20.0 /
                                                    options.speed,
                                            ).toInt()
                                        } else {
                                            0
                                        },
                                )
                                .copy(
                                    droppedZeroVolume =
                                        fnDropped,
                                )
                            val injected = McPlaysoundScan
                                .injectFunctionIntoSaveZip(
                                    save, cacheFile, result,
                                    rawTitle,
                                    syntax = eff,
                                    syntaxAutoDetect =
                                        commandStyle ==
                                        CommandStyle.FOLLOW,
                                    displayName = rawTitle,
                                    customCommandName =
                                        customCommand,
                                    bucketLineCap =
                                        bucketLineCap,
                                )
                            actualPlayCommand =
                                injected.playCommand
                            growthKB = ((cacheFile.length() -
                                save.length()).coerceAtLeast(0) /
                                1024)
                            val grownKB = ((cacheFile.length() -
                                save.length()).coerceAtLeast(0) /
                                1024)
                            injectNote = "单首函数注入完成，已导出存档副本" +
                                "（自检回读通过：${injected.noteCount} 音 · " +
                                "${injected.bucketCount} 桶），" +
                                "文件增长约 $grownKB KB；" +
                                injected.encryptionNote +
                                "；副本已打开命令开关" +
                                "（原存档不动）；语法 " +
                                if (injected.syntax ==
                                    CommandSyntax.INTERNATIONAL
                                ) {
                                    "国际新语法"
                                } else {
                                    "网易旧语法"
                                } + "。进世界输入 " +
                                "${injected.playCommand} " +
                                "开始播放，输入 " +
                                "${injected.playCommand}_stop " +
                                "停止。" +
                                receiptWarningText(
                                    injected.warnings,
                                )
                            fileReceipt = MusicExporter.receiptOf(cacheFile)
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
                                    // 显式选过才按选项；未显式
                                    // 默认跟随原存档加密状态
                                    saveEncryptionAutoFollow =
                                        !saveEncryptionExplicit,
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
                                } + "；" + result.encryptionNote +
                                (result.warning?.let { "；$it" } ?: "")
                            exportEncryption = run {
                                fun label(
                                    e: SaveEncryption,
                                ) = if (e ==
                                    SaveEncryption.ENCRYPTED
                                ) {
                                    "网易加密"
                                } else {
                                    "解密明文"
                                }
                                val op = when {
                                    result.inputEncryption ==
                                        result.outputEncryption ->
                                        if (saveEncryptionExplicit) {
                                            "未实际转换，保持" +
                                                "原状态"
                                        } else {
                                            "未操作，跟随" +
                                                "原状态"
                                        }
                                    result.outputEncryption ==
                                        SaveEncryption.ENCRYPTED ->
                                        "已实际加密"
                                    else -> "已实际解密"
                                }
                                "进来" + label(
                                    result.inputEncryption,
                                ) + "、出去" + label(
                                    result.outputEncryption,
                                ) + "；" + op + "（" +
                                    result.encryptionNote + "）"
                            }
                            fileReceipt = MusicExporter.receiptOf(cacheFile)
                        }
                        Ui2ExportKind.BATCH_INJECT_FUNCTION -> {
                            // 批量函数注入走 startBatchExport
                            // 多首链，单首入口到这里是接线错，
                            // 明说不冒充单首注入。
                            throw IllegalStateException(
                                "批量函数注入请从 06 多选进入",
                            )
                        }
                    }
                }
                run {
                    val est = expectedEstimate
                    val towerLoc = if (est != null) {
                        val o = options.towerOrigin(est.sizeX)
                        "塔占地最小角 X ${o.first} " +
                            "Y ${o.second} Z ${o.third}，" +
                            "占地 X ${o.first}.." +
                            "${o.first + est.sizeX - 1}、" +
                            "Y ${o.second}.." +
                            "${o.second + est.sizeY - 1}、" +
                            "Z ${o.third}.." +
                            "${o.third + est.sizeZ - 1}" +
                            "（${est.sizeX}×${est.sizeY}" +
                            "×${est.sizeZ}）"
                    } else {
                        "塔尺寸未记录"
                    }
                    when (kind) {
                        Ui2ExportKind.FLAT_ZIP -> {
                            exportForm = "网易版世界 zip"
                            exportLocation = towerLoc
                            exportEncryption =
                                "新建世界，无进来存档；" +
                                "出去" + if (options
                                    .saveEncryption ==
                                    SaveEncryption.ENCRYPTED
                                ) {
                                    "网易加密 db（新建时" +
                                        "写成加密）"
                                } else {
                                    "解密明文 db（新建时" +
                                        "写成明文）"
                                }
                        }
                        Ui2ExportKind.MCWORLD -> {
                            exportForm = "国际版 .mcworld"
                            exportLocation = towerLoc
                            exportEncryption =
                                "新建世界，无进来存档；" +
                                "出去" + if (options
                                    .saveEncryption ==
                                    SaveEncryption.ENCRYPTED
                                ) {
                                    "网易加密 db（新建时" +
                                        "写成加密）"
                                } else {
                                    "解密明文 db（新建时" +
                                        "写成明文）"
                                }
                        }
                        Ui2ExportKind.STRUCTURE -> {
                            exportForm =
                                "结构 .mcstructure"
                            exportLocation =
                                "无固定世界坐标：靠结构" +
                                "方块加载定位；结构名 " +
                                MusicExporter
                                    .effectiveStructureName(
                                        options,
                                    ) +
                                "；占地尺寸 " +
                                "${est?.sizeX}×" +
                                "${est?.sizeY}×" +
                                "${est?.sizeZ}"
                            exportEncryption =
                                "结构文件无 db，未加密/" +
                                "解密操作"
                        }
                        Ui2ExportKind.FUNCTION_PACK -> {
                            exportForm =
                                "函数行为包 .mcpack"
                            exportLocation =
                                "无塔：不占世界坐标"
                            exportEncryption =
                                "不涉及存档 db，未加密/" +
                                "解密操作"
                        }
                        Ui2ExportKind.INJECT_FUNCTION -> {
                            exportForm =
                                "函数注入存档副本 zip"
                            exportLocation =
                                "无塔：函数注入不占" +
                                "世界坐标"
                            exportEncryption = when {
                                injectNote?.contains(
                                    "网易加密 db 字节未改",
                                ) == true ->
                                    "进来网易加密、出去" +
                                    "网易加密；未操作，" +
                                    "跟随原状态"
                                injectNote?.contains(
                                    "明文 db 未改",
                                ) == true ->
                                    "进来解密明文、出去" +
                                    "解密明文；未操作，" +
                                    "跟随原状态"
                                else ->
                                    "加密跟随原存档，db " +
                                    "条目原样拷贝；未" +
                                    "实际加密/解密"
                            }
                        }
                        Ui2ExportKind.INJECT -> {
                            exportForm =
                                "命令方块塔注入存档" +
                                "副本 zip"
                            exportLocation = towerLoc +
                                if (options
                                    .towerOriginCustom
                                ) {
                                    "（自定义坐标）"
                                } else {
                                    "（按默认出生点推算；" +
                                        "实际以注入说明" +
                                        "坐标为准）"
                                }
                            // exportEncryption 已在注入
                            // 分支按进/出状态结构化填好
                            Unit
                        }
                        Ui2ExportKind.BATCH_INJECT_FUNCTION ->
                            Unit
                    }
                }
                if (injectNote == null) {
                    injectNote = "已生成 $actualFileName" + when {
                        kind == Ui2ExportKind.STRUCTURE ->
                            if (options.saveEncryption ==
                                SaveEncryption.ENCRYPTED
                            ) {
                                "（结构文件无 db，加密选项不适用）"
                            } else {
                                ""
                            }
                        options.saveEncryption ==
                            SaveEncryption.ENCRYPTED ->
                            "（加密存档：网易 db 加密）"
                        else -> "（解密存档：明文 db）"
                    }
                }
                val finalReceipt = fileReceipt
                    ?: throw IllegalStateException("导出未生成回执，请重试")
                require(finalReceipt.sizeBytes == cacheFile.length()) {
                    "导出回执与文件大小不一致，请重试"
                }
                currentCoroutineContext().ensureActive()
                progress = 1f
                stage = "生成完成，选择保存位置…"
                // 保留件不直接交保存框：主界面保存/取消后会删
                // 交出去的文件，直接交会让"再次保存"指向已删文件
                retainExport(
                    cacheFile, actualFileName, exportSourceKey,
                )
                pendingFile = null
                injectRetry = null
                val detail = (injectNote
                    ?: "已生成 $actualFileName") +
                    if (kind == Ui2ExportKind.FUNCTION_PACK ||
                        kind == Ui2ExportKind.INJECT_FUNCTION
                    ) {
                        " · ${expectedEstimate?.events} 音 · "
                    } else {
                        " · ${expectedEstimate?.blocks} 块 · "
                    } +
                    "${finalReceipt.sizeBytes / 1024} KB · " +
                    "SHA ${finalReceipt.shortSha}（已回读校验）" +
                    if (kind == Ui2ExportKind.STRUCTURE) {
                        "，结构名 " + MusicExporter
                            .effectiveStructureName(options)
                    } else {
                        ""
                    }
                receipt = Ui2Receipt(
                    exportSourceKey, rawTitle, actualFileName,
                    actualPlayCommand, detail,
                    sourceLabel = "工坊所选歌 · $rawTitle",
                    durationText = ui2DurationText(
                        current.durationSec,
                    ),
                    sizeText = (growthKB?.let {
                        "增长约 $it KB · "
                    } ?: "") +
                        "${finalReceipt.sizeBytes / 1024} KB · " +
                        "SHA ${finalReceipt.shortSha}",
                    headline = when (kind) {
                        Ui2ExportKind.INJECT ->
                            "塔注入完成，已导出存档副本"
                        Ui2ExportKind.INJECT_FUNCTION ->
                            "单首函数注入完成，已导出存档副本"
                        else -> "导出完成，未注入存档"
                    },
                    method = kind.label,
                    inGame = when (kind) {
                        Ui2ExportKind.INJECT_FUNCTION ->
                            "进副本世界输入 " +
                                "${actualPlayCommand ?: ""} " +
                                "播放，活动栏显示" +
                                "「$rawTitle」；原存档不动"
                        Ui2ExportKind.FUNCTION_PACK ->
                            "把 .mcpack 导入游戏并在世界" +
                                "行为包里启用，进世界输入 " +
                                "${actualPlayCommand ?: ""} " +
                                "播放，活动栏显示「$rawTitle」"
                        Ui2ExportKind.INJECT ->
                            "进副本世界按按钮播放" +
                                "「$rawTitle」；原存档不动"
                        Ui2ExportKind.STRUCTURE ->
                            "用结构方块把「$rawTitle」" +
                                "加载进已有存档后按按钮播放"
                        else ->
                            "导入世界后进世界按按钮播放" +
                                "「$rawTitle」"
                    },
                    exportedWhat = when (kind) {
                        Ui2ExportKind.INJECT,
                        Ui2ExportKind.INJECT_FUNCTION ->
                            "已导出存档副本：" +
                                actualFileName
                        Ui2ExportKind.FUNCTION_PACK ->
                            "函数行为包：" + actualFileName
                        Ui2ExportKind.STRUCTURE ->
                            "结构文件：" + actualFileName
                        else -> "世界文件：" + actualFileName
                    },
                    injectedWhat = when (kind) {
                        Ui2ExportKind.INJECT_FUNCTION ->
                            "函数行为包（${expectedEstimate?.events} 音，" +
                                "双写注册+命令开关）"
                        Ui2ExportKind.INJECT ->
                            "命令方块音乐塔" +
                                "（${expectedEstimate?.blocks} 块）"
                        else -> "未注入存档"
                    },
                    form = exportForm,
                    location = exportLocation,
                    encryption = exportEncryption,
                    kind = kind.name,
                    fingerprint = fingerprint,
                )
                status = detail
                statusError = false
                if (directImportMc &&
                    kind != Ui2ExportKind.STRUCTURE &&
                    kind != Ui2ExportKind.FUNCTION_PACK &&
                    kind != Ui2ExportKind.INJECT_FUNCTION
                ) {
                    val result = withContext(Dispatchers.IO) {
                        if (kind == Ui2ExportKind.MCWORLD) {
                            ci.kz.kotiya.midiplayer.workshop
                                .McDirectImport
                                .importMcWorld(context, cacheFile)
                        } else {
                            ci.kz.kotiya.midiplayer.workshop
                                .McDirectImport.installWorldZip(
                                    cacheFile, title,
                                )
                        }
                    }
                    when (result) {
                        is ci.kz.kotiya.midiplayer.workshop
                            .McDirectImport.Result.Launched -> {
                            ExportHistoryStore.recordOnce(
                                context,
                                kind.name + "|" + fingerprint +
                                    "|" + actualFileName,
                                "MC 工坊直接导入",
                                actualFileName,
                                receipt?.recordDetail() ?: "",
                            )
                            status = (status ?: "") + "；" +
                                result.note +
                                "。"
                        }
                        is ci.kz.kotiya.midiplayer.workshop
                            .McDirectImport.Result.Installed -> {
                            ExportHistoryStore.recordOnce(
                                context,
                                kind.name + "|" + fingerprint +
                                    "|" + actualFileName,
                                "MC 工坊直接导入",
                                actualFileName,
                                receipt?.recordDetail() ?: "",
                            )
                            status = (status ?: "") +
                                "；已直接导入 MC 世界：" +
                                result.dir.name +
                                "，进游戏世界列表"
                        }
                        is ci.kz.kotiya.midiplayer.workshop
                            .McDirectImport.Result.Failed -> {
                            status = (status ?: "") +
                                "；直接导入未成（" + result.reason +
                                "），改走保存文件"
                            handOffExport(cacheFile, actualFileName)
                        }
                    }
                } else {
                    if (directImportMc) {
                        status = (status ?: "") + when (kind) {
                            Ui2ExportKind.STRUCTURE ->
                                "；结构文件不支持直接导入，改走保存文件"
                            Ui2ExportKind.FUNCTION_PACK ->
                                "；函数行为包需在游戏内导入启用，改走保存文件"
                            Ui2ExportKind.INJECT_FUNCTION ->
                                "；注入函数存档改走保存文件"
                            else -> ""
                        }
                    }
                    handOffExport(cacheFile, actualFileName)
                }
            } catch (e: CancellationException) {
                pendingFile?.delete()
                status = "导出已取消"
                statusError = false
            } catch (e: Throwable) {
                pendingFile?.delete()
                status = "导出失败：" + wsFailureText(e)
                statusError = true
            } finally {
                exporting = false
                exportJob = null
            }
        }
        return true
    }

    var consumedSavePick by rememberSaveable(key = "ws_consumed_save") {
        mutableStateOf(0L)
    }
    LaunchedEffect(savePick?.second) {
        val pick = savePick ?: return@LaunchedEffect
        if (pick.second == consumedSavePick) return@LaunchedEffect
        if (pendingInjectKind !=
            Ui2ExportKind.BATCH_INJECT_FUNCTION &&
            sourceKind != Ui2SourceKind.SONG
        ) {
            consumedSavePick = pick.second
            return@LaunchedEffect
        }
        if (pendingInjectKind !=
            Ui2ExportKind.BATCH_INJECT_FUNCTION &&
            parsed == null
        ) {
            consumedSavePick = pick.second
            status = "先选一首曲目并等解析完成，再注入"
            statusError = true
            return@LaunchedEffect
        }
        // 不直接注入：先弹确认（存档/曲目/语法/原存档不动）
        pendingInject = pick
    }

    // 预览与导出同源：同一 optionsFor(side)；缓存键含全部
    // options 字段（标题/布局/边长/静音/音色/移调/音量/
    // 语法/预置/叠加）+ 解析对象身份，改任一设置预览真刷新
    val simOptions = if (parsed != null) optionsFor(side) else null
    val optionsKey = remember(parsed, simOptions) {
        val o = simOptions
        if (o == null) {
            "none"
        } else {
            listOf(
                System.identityHashCode(parsed).toString(),
                parsed?.fileName.orEmpty(),
                (parsed?.notes?.size ?: 0).toString(),
                o.title, o.structureName, o.layout.name,
                o.side.toString(),
                o.mutedChannels.sorted().joinToString(","),
                o.soundOverrides.entries.sortedBy { it.key }
                    .joinToString(",") { "${it.key}:${it.value.name}" },
                o.transpose.toString(), o.speed.toString(),
                o.channelVolumes.entries.sortedBy { it.key }
                    .joinToString(",") { "${it.key}:${it.value}" },
                o.syntax.name, o.syntaxAutoDetect.toString(),
                o.inventoryPreset.toString(),
                o.layerEnabled.toString(), o.layerSound.name,
                o.saveEncryption.name,
            ).joinToString("|")
        }
    }

    // 函数名/播放指令预览：与生成同源同口径异步算
    // （净化名+内容哈希），改名/换来源/改设置立刻重算；
    // 键不匹配时不显示旧预览，宁可显示计算中不误导。
    val previewSyntaxForKind = effectiveSyntax(
        Ui2ExportKind.INJECT_FUNCTION,
    )
    // 方式未选定前不算指令预览
    val previewKey = if (!methodChosen) {
        null
    } else when (sourceKind) {
        Ui2SourceKind.SONG -> if (parsed == null) {
            null
        } else {
            "song|" + currentSourceKey() + "|" +
                songExportTitle() + "|" + currentCommandName() + "|" +
                previewSyntaxForKind.name + "|" + optionsKey
        }
        Ui2SourceKind.ARCHIVE -> {
            val entry = selectedArchiveEntry
            val scanned = selectedArchiveScan
            if (entry == null || scanned == null ||
                scanned.playsoundCount == 0
            ) {
                null
            } else {
                "archive|" + currentSourceKey() + "|" +
                    archiveExportName(entry) + "|" + currentCommandName() + "|" +
                    previewSyntaxForKind.name + "|" +
                    System.identityHashCode(scanned) + "|" +
                    scanned.playsoundCount + "|" +
                    scanned.durationTicks
            }
        }
    }
    var previewBaseState by remember {
        mutableStateOf<Pair<String, String>?>(null)
    }
    var previewErrorState by remember {
        mutableStateOf<Pair<String, String>?>(null)
    }
    val previewBase = previewBaseState?.takeIf {
        it.first == previewKey && it.second.isNotEmpty()
    }?.second
    val previewEmpty = previewBaseState?.let {
        it.first == previewKey && it.second.isEmpty()
    } == true
    LaunchedEffect(previewKey) {
        val key = previewKey ?: return@LaunchedEffect
        delay(200)
        try {
            val base = withContext(Dispatchers.Default) {
                when (sourceKind) {
                    Ui2SourceKind.SONG -> {
                        val current = parsed
                            ?: return@withContext null
                        val opts = optionsFor(side).copy(
                            syntax = previewSyntaxForKind,
                        )
                        val (events, _) = MusicExporter
                            .functionEventsWithStats(current, opts)
                        if (events.isEmpty()) {
                            null
                        } else {
                            val result = McPlaysoundScan
                                .songResult(
                                    songExportTitle(), events,
                                    originalDurationTicks =
                                        if (current.durationSec > 0) {
                                            5 + kotlin.math.round(
                                                current.durationSec *
                                                    20.0 / opts.speed,
                                            ).toInt()
                                        } else {
                                            0
                                        },
                                )
                            McPlaysoundScan.previewBase(
                                result, songExportTitle(),
                                previewSyntaxForKind,
                                currentCustomCommand(),
                            )
                        }
                    }
                    Ui2SourceKind.ARCHIVE -> {
                        val entry = selectedArchiveEntry
                            ?: return@withContext null
                        val scanned = selectedArchiveScan
                            ?: return@withContext null
                        McPlaysoundScan.previewBase(
                            scanned, archiveExportName(entry),
                            previewSyntaxForKind,
                            currentCustomCommand(),
                        )
                    }
                }
            }
            previewBaseState = key to (base ?: "")
            previewErrorState = null
        } catch (e: CancellationException) {
            throw e
        } catch (e: Throwable) {
            // 预览算不出不拦生成，回执以实际生成为准；
            // OOM 明示降级，不误报没有可生成音符
            previewBaseState = key to ""
            previewErrorState = key to wsFailureText(e)
        }
    }

    // 开局选方式卡：每种实际方式一行，选后只显
    // 该方式卡片组（堆叠保留），状态隔离不串。
    if (showMethodPicker && methodPickerArmed && tab == 0) {
        MochiDialog(
            visible = true,
            onDismissRequest = {
                // 首次点外面关闭也走 chooseMethod 做
                // 状态隔离/来源同步；已选过重开再点
                // 外面只关弹窗，不清回执/状态。
                if (methodChosen) {
                    showMethodPicker = false
                } else {
                    chooseMethod(method)
                }
            },
            title = "选择什么方式？",
            message = "选后流水线只显示该方式的卡片，" +
                "其它方式不出现。",
            dismissOnOutsideTap = true,
            actions = persistentListOf(
                MochiDialogAction(
                    "就用「${method.title}」",
                    role = MochiDialogActionRole.Primary,
                ) { chooseMethod(method) },
            ),
        ) {
            // 横屏装不下 7 行：列可滚，底部方式不被裁（夜审 P1，
            // 与 iOS 同修）。
            Column(
                modifier = Modifier
                    .heightIn(max = 420.dp)
                    .scrollEdgeFadeVertical(),
                verticalArrangement =
                    Arrangement.spacedBy(8.dp),
            ) {
                for (item in Ui2PipelineMethod.entries) {
                    val sel = item == method
                    MochiSurface(
                        // 方式卡彩虹色恢复：每种一色深底
                        // 白字；选中橙环+勾。文字显式给色，
                        // 不靠 contentColor 传递（黑配黑根源）
                        modifier = Modifier.fillMaxWidth()
                            .then(
                                if (sel) {
                                    Modifier.border(
                                        2.dp,
                                        // 彩虹卡保留，选中环
                                        // mono 换强调色
                                        Ui2AccentStore.monoOr(
                                            Color(0xFFD97757),
                                            Win.Accent,
                                        ),
                                        Ui2InnerShape,
                                    )
                                } else {
                                    Modifier
                                },
                            ),
                        shape = Ui2InnerShape,
                        color = item.cardColor,
                        contentColor = Color.White,
                        onClick = { chooseMethod(item) },
                    ) {
                        Row(
                            Modifier.fillMaxWidth()
                                .padding(
                                    horizontal = 16.dp,
                                    vertical = 12.dp,
                                ),
                            verticalAlignment =
                                Alignment.CenterVertically,
                        ) {
                            Column(Modifier.weight(1f)) {
                                Text(
                                    item.title,
                                    color = Color.White,
                                    fontSize = 16.sp,
                                    fontWeight =
                                        FontWeight.Bold,
                                )
                                Text(
                                    item.detail,
                                    color = Color.White
                                        .copy(alpha = 0.88f),
                                    fontSize = 12.sp,
                                )
                            }
                            if (sel) {
                                MochiSelectionCheck(true)
                            }
                        }
                    }
                }
            }
        }
    }

    // 注入确认弹窗：MochiDialog（玻璃卡+滑选按钮），文案与
    // 确认/取消接线原样；动作 onClick 后库自动调
    // onDismissRequest，其赋值与动作内重复赋值同值无害。
    // 点外面关闭保留原 Dialog 行为（dismissOnOutsideTap）。
    pendingInject?.takeIf {
        sourceKind == Ui2SourceKind.SONG ||
            pendingInjectKind ==
            Ui2ExportKind.BATCH_INJECT_FUNCTION
    }?.let { pick ->
        val saveFile = pick.first
        // 目标存档已有外来函数重名：弹窗明示且确认
        // 禁用，回 06 改名后重新选档；自有旧包同名
        // 是重复注入，确认可用且明示将替换更新
        val dialogScan = remember(
            saveFile.path, saveFile.lastModified(),
        ) { ui2ExistingFunctionsInZip(saveFile) }
        val dialogExisting = dialogScan.first
        val dialogOwn = dialogScan.second
        val dialogRepeatNames = if (
            pendingInjectKind ==
            Ui2ExportKind.BATCH_INJECT_FUNCTION
        ) {
            batchSongs().mapNotNull {
                batchStoredCommand(it)
                    ?.takeIf { c -> c in dialogOwn }
            }
        } else if (
            pendingInjectKind ==
            Ui2ExportKind.INJECT_FUNCTION
        ) {
            listOfNotNull(
                currentCustomCommand()
                    ?.takeIf { it in dialogOwn },
            )
        } else {
            emptyList()
        }
        val dialogDuplicate = if (
            pendingInjectKind ==
            Ui2ExportKind.BATCH_INJECT_FUNCTION
        ) {
            batchSongs().firstNotNullOfOrNull { item ->
                commandDuplicateError(
                    batchStoredCommand(item),
                    selfSongId = item.id,
                    existing = dialogExisting,
                )?.let { "《${batchTitle(item)}》$it" }
            }
        } else if (
            pendingInjectKind ==
            Ui2ExportKind.INJECT_FUNCTION
        ) {
            commandDuplicateError(
                currentCustomCommand(),
                selfSongId = song?.id,
                existing = dialogExisting,
            )
        } else {
            null
        }
        // 曲目+指令清单：前 5 首 + 等 N 首，
        // 列表限高滚动；警告置顶，删语法/加密长段
        val dialogLines = when {
            pendingInjectKind ==
                Ui2ExportKind.BATCH_INJECT_FUNCTION -> {
                val all = batchSongs()
                all.take(5).map {
                    "《${batchTitle(it)}》" +
                        "/function ${batchCommand(it)}"
                } + if (all.size > 5) {
                    listOf("等 ${all.size} 首")
                } else {
                    emptyList()
                }
            }
            pendingInjectKind ==
                Ui2ExportKind.INJECT_FUNCTION ->
                listOf(
                    "《${songExportTitle()}》" +
                        (previewBase?.let {
                            "/function $it"
                        } ?: ""),
                )
            batchSongs().size >= 2 -> {
                val all = batchSongs()
                all.take(5).map {
                    "《${batchTitle(it)}》结构名 " +
                        MusicExporter.effectiveStructureName(
                            optionsFor(16).copy(
                                title = batchTitle(it),
                            ),
                        )
                } + if (all.size > 5) {
                    listOf("等 ${all.size} 首")
                } else {
                    emptyList()
                }
            }
            else -> listOf(
                "《${songExportTitle()}》结构名 " +
                    MusicExporter.effectiveStructureName(
                        optionsFor(16),
                    ),
            )
        }
        val dialogWidth = minOf(
            560.dp,
            (LocalConfiguration.current.screenWidthDp - 48)
                .coerceAtLeast(240).dp,
        )
        MochiDialog(
            visible = true,
            onDismissRequest = {
                consumedSavePick = pick.second
                pendingInject = null
            },
            title = when {
                pendingInjectKind ==
                    Ui2ExportKind.BATCH_INJECT_FUNCTION ->
                    "批量函数注入存档副本？"
                pendingInjectKind ==
                    Ui2ExportKind.INJECT_FUNCTION ->
                    "单首函数注入存档副本？"
                batchSongs().size >= 2 ->
                    "塔批量注入存档副本？"
                else -> "塔注入存档副本？"
            },
            message =
                // 警告置顶：重名/重复注入/批量警告
                (dialogDuplicate?.let { "⚠ $it\n" } ?: "") +
                    if (dialogDuplicate == null &&
                        dialogRepeatNames.isNotEmpty()
                    ) {
                        "重复注入：存档里已有工坊旧包 " +
                            dialogRepeatNames.joinToString(
                                "、",
                            ) { "/function $it" } +
                            "，确认后替换更新旧包，" +
                            "其余内容保留。\n"
                    } else {
                        ""
                    } +
                    if (pendingInjectKind ==
                        Ui2ExportKind.BATCH_INJECT_FUNCTION
                    ) {
                        batchWarning()?.let { "⚠ $it\n" }
                            ?: ""
                    } else {
                        ""
                    } +
                    "存档：${saveFile.name}\n" +
                    "原存档不动，生成副本后另选保存位置。",
            dismissOnOutsideTap = true,
            actions = persistentListOf(
                MochiDialogAction(
                    "取消",
                    role = MochiDialogActionRole.Cancel,
                ) {
                    consumedSavePick = pick.second
                    pendingInject = null
                    status = "已取消注入，原存档未改动"
                    statusError = false
                },
                MochiDialogAction(
                    "确认注入",
                    role = MochiDialogActionRole.Primary,
                    enabled = !exporting &&
                        dialogDuplicate == null,
                ) {
                    consumedSavePick = pick.second
                    pendingInject = null
                    val batch = pendingInjectKind ==
                        Ui2ExportKind.BATCH_INJECT_FUNCTION
                    // 落到当前方式主操作步：塔方式无06，
                    // 写死5会无卡展开藏进度/取消入口
                    expanded = method.steps.last()
                    val started = if (batch) {
                        startBatchExport(saveFile)
                    } else if (pendingInjectKind ==
                        Ui2ExportKind.INJECT &&
                        batchSongs().size >= 2
                    ) {
                        startBatchTowerExport(saveFile)
                    } else {
                        startExport(pendingInjectKind, saveFile)
                    }
                    if (!started) {
                        // 语法/混音警告拦截：保留重试入口，
                        // 看完警告点"按警告继续注入"免重选存档
                        injectRetry = saveFile
                    }
                },
            ),
        ) {
            Column(
                modifier = Modifier
                    .widthIn(max = dialogWidth)
                    .heightIn(max = 180.dp)
                    .scrollEdgeFadeVertical(),
                verticalArrangement =
                    Arrangement.spacedBy(4.dp),
            ) {
                parseWarning?.let {
                    Text(
                        "⚠ $it",
                        color = WsWarn, fontSize = 12.sp,
                        fontWeight = FontWeight.Bold,
                    )
                }
                dialogLines.forEach { line ->
                    Text(
                        line,
                        color = Win.TextMain,
                        fontSize = 13.sp,
                    )
                }
            }
        }
    }

    // 平板化：宽窗（>=700dp）左步骤轨 + 右详情分区，
    // 窄窗/竖屏保持单列层叠卡；步骤内容同一份接线。
    // 步骤轨/内边距/详情列数随窗宽分档：旧版 700dp 就固定
    // 304dp 轨+详情双列，详情只剩约 390dp 双列互相挤；
    // 1400dp 又仍双列大片浪费。
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val wide = maxWidth >= 700.dp
        val railW = when {
            maxWidth >= 1400.dp -> 336.dp
            maxWidth >= 1080.dp -> 304.dp
            else -> 232.dp
        }
        // 左右边距统一 20（窄窗靠顶栏收纳保标题，不靠缩边距）
        val pagePad = ShellTokens.PageMargin
        // 窄窗顶栏收纳：<420dp 段标签缩短+胶囊紧凑内边距，
        // 320dp/大字体下标题仍有截断空间不溢出
        val compactBar = maxWidth < 420.dp
        // 大字体再收一档：段标签缩到两字，标题不被压没
        val hugeFont = LocalDensity.current.fontScale > 1.3f
        // 详情区实际可用宽（宽窗扣轨+间距，窄窗即整宽）
        val detailW = if (wide) {
            maxWidth - pagePad * 2 - railW - 16.dp
        } else {
            maxWidth - pagePad * 2
        }
        // 卡片列数按详情宽：<540 单列不挤，>=980 三列吃满宽屏
        val detailCols = when {
            detailW >= 980.dp -> 3
            detailW >= 540.dp -> 2
            else -> 1
        }
        val recordCols = when {
            maxWidth >= 1200.dp -> 3
            maxWidth >= 700.dp -> 2
            else -> 1
        }
        fun summaryFor(index: Int): String {
            if (sourceKind == Ui2SourceKind.ARCHIVE) {
                return when (index) {
                    0 -> selectedArchiveEntry?.name
                        ?: "导入存档压缩包"
                    1 -> when (commandStyle) {
                        CommandStyle.FOLLOW -> "跟随格式（自动）"
                        CommandStyle.NETEASE -> "网易旧语法"
                        CommandStyle.INTERNATIONAL ->
                            "国际新语法"
                    }
                    2, 3, 4 -> "存档来源不参与"
                    5 -> when (method) {
                        Ui2PipelineMethod.FUNCTION_MULTI ->
                            if (batchSongs().size >= 2) {
                                "已勾选 ${batchSongs().size} 首 · 批量 · 约 " +
                                    "${batchTotalFiles()} 个文件"
                            } else {
                                "01 勾选 2 首以上自动批量"
                            }
                        Ui2PipelineMethod.FUNCTION_PACK ->
                            "只导出 .mcpack · 不注入"
                        Ui2PipelineMethod.ARCHIVE_MUSIC ->
                            "存档已有音乐 · 转换注入副本"
                        else -> if (batchSongs().size == 1) {
                            "已勾选 1 首 · 单首注入"
                        } else {
                            "注入存档副本 · /function 播放"
                        }
                    }
                    6 -> method.title
                    else -> visibleReceipt?.fileName
                        ?: currentSourceName()
                }
            }
            return when (index) {
                0 -> songExportTitle() +
                    if (parseWarning != null) {
                        " · 部分解析"
                    } else {
                        ""
                    }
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
                    "${it.blocks} 块 · " +
                        "${it.sizeX}×${it.sizeY}×${it.sizeZ}"
                } ?: if (estimating) "估算中…" else "待估算"
                4 -> estimate?.let {
                    "${it.events} 条命令"
                } ?: "—"
                5 -> when (method) {
                    Ui2PipelineMethod.FUNCTION_MULTI ->
                        if (batchSongs().size >= 2) {
                            "已勾选 ${batchSongs().size} 首 · 批量 · 约 " +
                                "${batchTotalFiles()} 个文件"
                        } else {
                            "01 勾选 2 首以上自动批量"
                        }
                    Ui2PipelineMethod.FUNCTION_PACK ->
                        "只导出 .mcpack · 不注入"
                    Ui2PipelineMethod.ARCHIVE_MUSIC ->
                        "存档已有音乐 · 转换注入副本"
                    else -> if (batchSongs().size == 1) {
                        "已勾选 1 首 · 单首注入"
                    } else {
                        "注入存档副本 · /function 播放"
                    }
                }
                6 -> method.title
                else -> visibleReceipt?.fileName
                    ?: songExportTitle()
            }
        }
        val stepContent: @Composable (Int) -> Unit = { index ->
            if (sourceKind == Ui2SourceKind.ARCHIVE &&
                index in 2..4
            ) {
                Text(
                    "当前来源是存档已有音乐：声部/布局/" +
                        "模拟器只对工坊所选歌生效，这一步不参与" +
                        "生成。换方式后才会显示。",
                    color = WsOrangeText,
                    fontSize = if (wide) 14.sp else 13.sp,
                )
            } else when {
                index == 0 -> {
                    if (sourceKind == Ui2SourceKind.ARCHIVE) {
                        // 存档来源：导入→选一个存档→扫描。
                        // 其余存档只作选择项，不各带一套按钮。
                        Text(
                            "识别存档已有音乐，" +
                                "不注入工坊所选歌。加密/明文自动" +
                                "识别，原包不动。",
                            color = wsInk(0.8f),
                            fontSize = 12.sp,
                        )
                        Spacer(Modifier.height(8.dp))
                        Ui2PrimaryButton(
                            if (archiveBusy) "处理中…" else
                                "导入存档压缩包（.zip / .mcworld）",
                            Modifier.fillMaxWidth(),
                        ) {
                            if (!archiveBusy) onPickArchive()
                        }
                        if (archiveSaves.isEmpty()) {
                            Spacer(Modifier.height(8.dp))
                            Text(
                                "还没有导入存档。导入后在这里" +
                                    "选一个存档扫描，06 步改名" +
                                    "生成。",
                                color = wsInk(0.75f),
                                fontSize = 12.sp,
                            )
                        }
                        for (entry in archiveSaves) {
                            val sel = entry.dir.path ==
                                selectedArchiveEntry?.dir?.path
                            Spacer(Modifier.height(8.dp))
                            MochiSurface(
                                modifier = Modifier.fillMaxWidth()
                                    // 选中指示环保留（未选零描边，非装饰边）
                                    .border(
                                        if (sel) 1.5.dp else 0.dp,
                                        if (sel) {
                                            DuetTokens.OrangeIndicator
                                        } else {
                                            Color.Transparent
                                        },
                                        Ui2InnerShape,
                                    ),
                                enabled = !archiveBusy,
                                shape = Ui2InnerShape,
                                color = if (sel) {
                                    WsSelectedFill
                                } else {
                                    WsInnerFill
                                },
                                contentColor = if (sel) {
                                    WsOnSelected } else { WsInk },
                                onClick = {
                                    selectedArchivePath =
                                        entry.dir.path
                                    copiedPlayCommand = null
                                },
                            ) {
                                Row(
                                    Modifier.fillMaxWidth()
                                        .padding(
                                            horizontal = 16.dp,
                                            vertical = 8.dp,
                                        ),
                                    verticalAlignment =
                                        Alignment.CenterVertically,
                                ) {
                                    Column(Modifier.weight(1f)) {
                                        Text(
                                            entry.name,
                                            color = if (sel) {
                                                WsOnSelected } else { WsInk },
                                            fontSize = 14.sp,
                                            fontWeight =
                                                FontWeight.Bold,
                                            maxLines = 2,
                                            overflow =
                                                TextOverflow.Ellipsis,
                                        )
                                        Text(
                                            "进来是" +
                                                entry.encryptionLabel +
                                                (archiveScans[
                                                    entry.dir.path
                                                ]?.let {
                                                    " · 已扫描 " +
                                                        "${it.playsoundCount} 音"
                                                } ?: " · 未扫描"),
                                            color = if (sel) {
                                                WsOnSelected.copy(alpha = 0.65f) } else { wsInk(0.75f) },
                                            fontSize = 12.sp,
                                        )
                                    }
                                    if (sel) {
                                        Spacer(Modifier.width(8.dp))
                                        MochiSelectionCheck(true)
                                    }
                                }
                            }
                        }
                        selectedArchiveEntry?.let { entry ->
                            Spacer(Modifier.height(10.dp))
                            Ui2PrimaryButton(
                                when {
                                    archiveBusy -> "处理中…"
                                    selectedArchiveScan != null ->
                                        "重新扫描「${entry.name}」"
                                    else ->
                                        "扫描「${entry.name}」里已有的歌"
                                },
                                Modifier.fillMaxWidth(),
                                enabled = !archiveBusy,
                            ) {
                                scanArchive(entry)
                            }
                            selectedArchiveScan?.let { scanned ->
                                Spacer(Modifier.height(8.dp))
                                Text(
                                    (scanned.detectedTitle?.let {
                                        "识别原曲名「$it」 · "
                                    } ?: "") +
                                        "${scanned.playsoundCount} 音 · " +
                                        "${scanned.sequenceCount} 条序列 · " +
                                        "时长 " + ui2DurationText(
                                            scanned.durationTicks /
                                                20.0,
                                        ) +
                                        " · 命令方块 " +
                                        "${scanned.commandBlockCount} 个" +
                                        if (scanned.discardedSequences > 0) {
                                            " · 丢弃 " +
                                                "${scanned.discardedSequences} 序列/" +
                                                "${scanned.discardedNotes} 音"
                                        } else {
                                            ""
                                        },
                                    color = WsInk,
                                    fontSize = 13.sp,
                                    fontWeight = FontWeight.SemiBold,
                                )
                                Text(
                                    "当前：${scanned.encryptionState.label}" +
                                        " · 曲名已自动填好，去 06 " +
                                        "改名/生成",
                                    color = wsInk(0.8f),
                                    fontSize = 12.sp,
                                )
                                for (warning in scanned.warnings) {
                                    Text(
                                        warning,
                                        color = wsInk(0.75f),
                                        fontSize = 11.sp,
                                    )
                                }
                            }
                        }
                    } else if (song == null) {
                        Text(
                            "曲库为空：先导入一首 MIDI 再来工坊，" +
                                "或在方式条切到「存档已有音乐」。",
                            color = WsOrangeText,
                            fontSize = if (wide) 14.sp else 13.sp,
                        )
                    } else {
                        Text(
                            song.subtitleFor(displayTitle(song)),
                            color = wsInk(0.8f),
                            fontSize = 12.sp,
                        )
                        // 导入曲名只读对照；自定义名只有
                        // 06 步一份，默认已填工坊所选歌原名。
                        Text(
                            "导入曲名：" + (parsed?.trackNames
                                ?.firstOrNull()?.takeIf {
                                    it.isNotBlank()
                                } ?: parsed?.fileName
                                ?: song.file?.name ?: "—") +
                                " · 导出名默认「" +
                                songDefaultName() +
                                "」，去 06 可改",
                            color = wsInk(0.75f),
                            fontSize = 11.sp,
                        )
                        parseError?.let {
                            Spacer(Modifier.height(6.dp))
                            Text(it, color = WsDanger,
                                fontSize = 12.sp)
                        }
                        parseWarning?.let {
                            Spacer(Modifier.height(6.dp))
                            Text(
                                "⚠ $it",
                                color = WsWarn,
                                fontSize = 12.sp,
                                fontWeight = FontWeight.Bold,
                            )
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
                        // 01 勾选控件在函数/结构/塔方式
                        // 出现（塔勾多首批量注入）。
                        val showCheckControls =
                            method ==
                            Ui2PipelineMethod.FUNCTION_SINGLE ||
                            method ==
                            Ui2PipelineMethod.FUNCTION_MULTI ||
                            method ==
                            Ui2PipelineMethod.FUNCTION_PACK ||
                            method ==
                            Ui2PipelineMethod.STRUCTURE ||
                            method ==
                            Ui2PipelineMethod.TOWER_INJECT
                        // trim 只算一次：旧版逐首 trim 两遍
                        // （每首歌两次字符串分配），搜索时
                        // 每次重组全库重滤。
                        val batchQuery = batchSearch.trim()
                        val filteredSongs =
                            if (batchQuery.isEmpty()) {
                                songs
                            } else {
                                songs.filter {
                                    displayTitle(it).contains(
                                        batchQuery,
                                        ignoreCase = true,
                                    ) || it.id.contains(
                                        batchQuery,
                                        ignoreCase = true,
                                    )
                                }
                            }
                        if (showCheckControls) {
                        // 统一搜索框：与曲库/搜索页同
                        // MochiSearchBar 同高48同材质
                        MochiSearchBar(
                            query = batchSearch,
                            onQueryChange = {
                                batchSearch = it
                            },
                            modifier = Modifier.fillMaxWidth(),
                            placeholder = "搜索歌曲",
                            cancelText = "取消搜索",
                            height = 48.dp,
                        )
                        Spacer(Modifier.height(8.dp))
                        Row(
                            Modifier.fillMaxWidth(),
                            verticalAlignment =
                                Alignment.CenterVertically,
                        ) {
                            Text(
                                "已选 ${batchIds.count { id -> id in songIds }} 首" + if (method == Ui2PipelineMethod.STRUCTURE) "（勾多首结构自动批量）" else "（勾1首单注入 · 勾多首批量）",
                                color = WsInk,
                                fontSize = 13.sp,
                                fontWeight = FontWeight.Bold,
                                modifier = Modifier.weight(1f),
                            )
                            DuetTextButton(
                                text = "全选当前列表",
                                color = WsInk,
                                enabled = !exporting,
                            ) { setBatchIds(
                                        batchIds +
                                            filteredSongs
                                                .map { it.id },
                                    ) }
                            DuetTextButton(
                                text = "反选当前列表",
                                color = WsInk,
                                enabled = !exporting,
                            ) { val ids = batchIds
                                        .toMutableSet()
                                    filteredSongs.forEach {
                                        if (it.id in ids) {
                                            ids.remove(it.id)
                                        } else {
                                            ids.add(it.id)
                                        }
                                    }
                                    setBatchIds(ids) }
                            if (batchIds.isNotEmpty()) {
                                DuetTextButton(
                                text = "清空",
                                color = WsInk,
                                enabled = !exporting,
                            ) { setBatchIds(emptySet()) }
                            }
                        }
                        }
                        if (filteredSongs.isEmpty()) {
                            Text(
                                "没有匹配「$batchSearch」的歌",
                                color = wsInk(0.75f),
                                fontSize = 12.sp,
                            )
                            Spacer(Modifier.height(8.dp))
                        }
                        val songCols = detailCols
                        // 懒加载：曲库无上限，旧版限高
                        // verticalScroll+chunked 全量组合每首
                        // （含 48dp 勾选热区），几百首展开 01
                        // 就卡。改 LazyVerticalGrid 只组合
                        // 可见行；高按行数估（行高 64=48 热区
                        // +上下 8 内边距）封顶原 280/440，
                        // 少量歌不留空高。
                        val songRows =
                            (filteredSongs.size + songCols - 1) /
                                songCols.coerceAtLeast(1)
                        ScrollFadeLazyVerticalGrid(
                            columns = GridCells.Fixed(
                                songCols.coerceAtLeast(1),
                            ),
                            modifier = Modifier.fillMaxWidth().height(
                                minOf(
                                    if (wide) 440.dp else 280.dp,
                                    (songRows * 72 - 8)
                                        .coerceAtLeast(0).dp,
                                ),
                            ),
                            horizontalArrangement =
                                Arrangement.spacedBy(8.dp),
                            verticalArrangement =
                                Arrangement.spacedBy(8.dp),
                        ) {
                            // key 带下标：曲库出现重复 id
                            // 时纯 id key 会让 LazyGrid
                            // 抛重复 key 闪退
                            // count 版 items 是 LazyGridScope
                            // 成员函数,别名导入只带扩展重载,
                            // gridItems(size) 推断不出 index;
                            // 用 itemsIndexed 扩展,index/item
                            // 类型由 List 重载定死
                            gridItemsIndexed(
                                filteredSongs,
                                key = { index, item ->
                                    item.id + "#" + index
                                },
                            ) { _, item ->
                                        val sel = item.id == song.id
                                        MochiSurface(
                                            modifier = Modifier
                                                .fillMaxWidth()
                                                .border(
                                                    if (sel) {
                                                        1.5.dp
                                                    } else {
                                                        0.dp
                                                    },
                                                    if (sel) {
                                                        DuetTokens
                                                            .OrangeIndicator
                                                    } else {
                                                        Color
                                                            .Transparent
                                                    },
                                                    Ui2InnerShape,
                                                ),
                                            enabled = !exporting,
                                            shape = Ui2InnerShape,
                                            color = if (sel) {
                                                WsSelectedFill
                                } else {
                                    WsInnerFill
                                },
                                            contentColor = if (sel) {
                                                WsOnSelected } else { WsInk },
                                            onClick = {
                                                pickedId = item.id
                                            },
                                        ) {
                                        Row(
                                            Modifier.fillMaxWidth()
                                                .padding(
                                                    horizontal = 16.dp,
                                                    vertical = 8.dp,
                                                ),
                                            verticalAlignment =
                                                Alignment.CenterVertically,
                                        ) {
                                            if (showCheckControls) {
                                            DuetCheckToggle(
                                checked = item.id in batchIds,
                                description = "勾选" + displayTitle(item),
                                enabled = !exporting,
                                onCheckedChange = { setBatchIds(
                                                            if (item.id in batchIds) {
                                                                batchIds - item.id
                                                            } else {
                                                                batchIds + item.id
                                                            },
                                                        ) },
                            )
                                            }
                                            Text(
                                                displayTitle(item),
                                                color = if (sel) {
                                                    WsOnSelected } else { WsInk },
                                                fontSize = if (wide) 15.sp else 14.sp,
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
                                                item.subtitleFor(displayTitle(item)),
                                                color = if (sel) {
                                                    WsOnSelected.copy(alpha = 0.6f) } else { wsInk(0.75f) },
                                                fontSize = 11.sp,
                                                maxLines = 1,
                                            )
                                        }
                                        }
                            }
                        }
                    }
                }
                index == 1 -> {
                    Ui2WsSyntaxGrid(commandStyle, detailW >= 620.dp) { setStyle(it) }
                    if (samples.isNotEmpty()) {
                        Spacer(Modifier.height(10.dp))
                        Text(
                            "命令样例",
                            color = WsInk,
                            fontSize = if (wide) 14.sp else 13.sp,
                            fontWeight = FontWeight.Bold)
                        for (sample in samples.take(3)) {
                            Text(
                                sample,
                                color = wsInk(0.8f),
                                fontSize = if (wide) 12.sp else 11.sp,
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }
                }
                index == 2 -> {
                    val channels = parsed?.channels ?: emptyList()
                    if (channels.isEmpty()) {
                        Text("暂无声部",
                            color = WsOrangeText,
                            fontSize = if (wide) 14.sp else 13.sp)
                    }
                    // 声部块：标题行 + 音色横滑行，窄窗不挤；
                    // 宽窗详情区双列网格
                    val channelItem: @Composable (ChannelInfo) -> Unit = { ch ->
                        val muted = ch.channel in mutedVoices
                        val sound = soundOverrides[ch.channel]
                            ?: ch.defaultSound
                        MochiSurface(
                            modifier = Modifier.fillMaxWidth(),
                            shape = Ui2InnerShape,
                            color = WsInnerFill,
                            contentColor = WsInk,
                        ) {
                        Column(
                            Modifier.fillMaxWidth()
                                .padding(horizontal = 12.dp, vertical = 8.dp),
                        ) {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Column(Modifier.weight(1f)) {
                                    Text(
                                        "通道 ${ch.channel + 1} · " +
                                            if (ch.isDrums) {
                                                "鼓组"
                                            } else {
                                                "音色 ${sound.label}"
                                            },
                                        color = WsInk,
                                        fontSize = if (wide) 14.sp else 13.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                    Text(
                                        "${ch.noteCount} 音符",
                                        color = wsInk(0.75f),
                                        fontSize = 11.sp,
                                    )
                                }
                                Ui2Chip(if (muted) "已静音" else "静音", muted) {
                                    mutedVoices = if (muted) {
                                        mutedVoices - ch.channel
                                    } else {
                                        mutedVoices + ch.channel
                                    }
                                }
                            }
                            if (!ch.isDrums) {
                                Spacer(Modifier.height(6.dp))
                                Ui2WsSoundGrid(sound) { s ->
                                    soundOverrides =
                                        soundOverrides + (ch.channel to s)
                                }
                            }
                        }
                        }
                    }
                    // 列数按最小通道宽 320dp：可用宽扣步骤
                    // 卡横 padding 后 (宽+间距)/(320+间距)
                    // 向下取整 clamp 1..3，铺满不挤
                    val channelAvailW = detailW -
                        (if (wide) 32.dp else 24.dp)
                    val channelCols = (
                        (channelAvailW.value + 8f) / 328f
                        ).toInt().coerceIn(1, 3)
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        for (row in channels.chunked(channelCols)) {
                            Row(
                                Modifier.fillMaxWidth(),
                                horizontalArrangement =
                                    Arrangement.spacedBy(8.dp),
                            ) {
                                for (ch in row) {
                                    Box(Modifier.weight(1f)) {
                                        channelItem(ch)
                                    }
                                }
                                repeat(channelCols - row.size) {
                                    Spacer(Modifier.weight(1f))
                                }
                            }
                        }
                    }
                    Spacer(Modifier.height(8.dp))
                    Ui2SwitchRow(
                        "多音色叠加",
                        "块数约翻倍",
                        layerEnabled,
                    ) { layerEnabled = it }
                    if (layerEnabled) {
                        Text("叠加音色", color = wsInk(0.8f),
                            fontSize = 12.sp, fontWeight = FontWeight.Bold)
                        Spacer(Modifier.height(6.dp))
                        Ui2WsSoundGrid(layerSound) { s ->
                            layerSoundName = s.name
                        }
                    }
                    Ui2SwitchRow(
                        "带入混音台",
                        if (mixerAvailable) {
                            "静音/独奏/音量/移调随导出"
                        } else {
                            "选正在播放的曲后可用"
                        },
                        // 显示实际生效态：条件不满足时即使记住
                        // 开着也显示关，不假装已带入
                        mixerApplies,
                        enabled = mixerAvailable,
                    ) { applyMixer = it }
                }
                index == 3 -> {
                    Ui2WsLayoutGrid(layout, detailW >= 620.dp) { layoutName = it.name }
                    Spacer(Modifier.height(12.dp))
                    val est = estimate
                    if (est == null) {
                        Text(
                            if (estimating) {
                                "估算中…"
                            } else {
                                "选曲解析后自动估算占地"
                            },
                            color = WsOrangeText,
                            fontSize = if (wide) 14.sp else 13.sp,
                        )
                    } else {
                        Row(
                            Modifier.fillMaxWidth(),
                            horizontalArrangement =
                                Arrangement.SpaceBetween,
                        ) {
                            Ui2Stat("命令块", "${est.blocks}", wide)
                            Ui2Stat(
                                "占地",
                                "${est.sizeX}×${est.sizeY}×${est.sizeZ}",
                                wide,
                            )
                            Ui2Stat("命令", "${est.events}", wide)
                            Ui2Stat("边长", "$side", wide)
                        }
                        if (est.overLimit) {
                            Spacer(Modifier.height(8.dp))
                            Text(
                                "超限，导出会被拦截：" +
                                    "${est.overLimitReason}；" +
                                    "关叠加、静音声部或换布局",
                                color = WsDanger,
                                fontSize = 12.sp,
                                fontWeight = FontWeight.Bold,
                            )
                        }
                        if (density.isNotEmpty()) {
                            Spacer(Modifier.height(12.dp))
                            Text("音符密度（全曲）",
                                color = WsInk, fontSize = 12.sp,
                                fontWeight = FontWeight.Bold)
                            Canvas(
                                Modifier.fillMaxWidth()
                                    .height(if (wide) 84.dp else 54.dp),
                            ) {
                                val maxV = density.max()
                                    .coerceAtLeast(0.001f)
                                val bw = size.width / density.size
                                density.forEachIndexed { i, v ->
                                    val h = (v / maxV) * size.height
                                    drawRoundRect(
                                        color = wsInk(0.85f),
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
                    // 塔生成坐标（塔模块内选点）：默认
                    // 出生点附近，自定义 XYZ 占地最小角，
                    // 预览显示坐标与占地，防盖建筑。
                    Ui2SwitchRow(
                        "自定义塔生成坐标 XYZ",
                        "关=默认出生点附近",
                        towerOriginCustom,
                    ) { towerOriginCustom = it }
                    if (towerOriginCustom) {
                        Spacer(Modifier.height(8.dp))
                        Row(
                            Modifier.fillMaxWidth(),
                            horizontalArrangement =
                                Arrangement.spacedBy(8.dp),
                        ) {
                            for ((label, value, setter) in listOf(
                                Triple("X", towerXText) {
                                    v: String -> towerXText = v
                                },
                                Triple("Y", towerYText) {
                                    v: String -> towerYText = v
                                },
                                Triple("Z", towerZText) {
                                    v: String -> towerZText = v
                                },
                            )) {
                                Column(Modifier.weight(1f)) {
                                    Text(
                                        label,
                                        color = wsInk(0.8f),
                                        fontSize = 12.sp,
                                        fontWeight =
                                            FontWeight.Bold,
                                    )
                                    MochiTextField(
                                        value = value,
                                        onValueChange = { input ->
                                            setter(
                                                input.filter {
                                                    it.isDigit() ||
                                                        it == '-'
                                                }.take(9),
                                            )
                                        },
                                        modifier =
                                            Modifier.fillMaxWidth(),
                                        placeholder = label,
                                        singleLine = true,
                                        textStyle = TextStyle(
                                            color = WsInk,
                                            fontSize = 14.sp,
                                        ),
                                        colors =
                                            MochiTextFieldDefaults
                                                .colors(
                                                    container = WsFieldFill,
                                                    content =
                                                        WsInk,
                                                    placeholder =
                                                        wsInk(0.75f),
                                                    cursor =
                                                        WsInk,
                                                    icon = wsInk(0.75f),
                                                    supporting =
                                                        wsInk(0.75f),
                                                ),
                                    )
                                }
                            }
                        }
                    }
                    Spacer(Modifier.height(8.dp))
                    Text(
                        if (towerOriginCustom) {
                            val x = towerXText.toIntOrNull() ?: 0
                            val y = towerYText.toIntOrNull() ?: 10
                            val z = towerZText.toIntOrNull() ?: 4
                            val est2 = estimate
                            if (est2 != null) {
                                "生成坐标 X $x Y $y Z $z" +
                                    "（占地最小角），占地" +
                                    " X $x..${x + est2.sizeX - 1}、" +
                                    "Y $y..${y + est2.sizeY - 1}、" +
                                    "Z $z..${z + est2.sizeZ - 1}。"
                            } else {
                                "生成坐标 X $x Y $y Z $z" +
                                    "（占地最小角）。"
                            }
                        } else {
                            "生成坐标：默认出生点附近" +
                                "（注入时按存档出生点解析" +
                                (estimate?.let {
                                    "，占地 ${it.sizeX}×" +
                                        "${it.sizeY}×${it.sizeZ}"
                                } ?: "") +
                                "）；世界导出在出生点" +
                                " 0,10,0 附近。"
                        },
                        color = WsOrangeText,
                        fontSize = 12.sp,
                    )
                    Spacer(Modifier.height(4.dp))
                    Text(
                        "⚠ 加载/生成前先确认占地范围内" +
                            "没有建筑，避免覆盖。默认坐标" +
                            "在出生点附近（Z 向偏移 4 格，" +
                            "不压出生点）。",
                        color = WsWarn,
                        fontSize = 11.sp,
                        fontWeight = FontWeight.SemiBold,
                    )
                    Spacer(Modifier.height(8.dp))
                    Text(
                        "结构名（命名空间:名称）",
                        color = wsInk(0.8f),
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Bold,
                    )
                    Spacer(Modifier.height(4.dp))
                    MochiTextField(
                        value = structureNameText,
                        onValueChange = {
                            structureNameText = it.take(64)
                        },
                        modifier = Modifier.fillMaxWidth(),
                        placeholder = "mystructure:音乐",
                        singleLine = true,
                        clearButton = false,
                        textStyle = TextStyle(
                            color = WsInk,
                            fontSize = 14.sp,
                        ),
                        colors = MochiTextFieldDefaults.colors(
                            container = WsFieldFill,
                            content = WsInk,
                            placeholder = wsInk(0.75f),
                            cursor = WsInk,
                            icon = wsInk(0.75f),
                            supporting = wsInk(0.75f),
                        ),
                    )
                    Text(
                        MusicExporter.structureNameError(
                            structureNameText,
                        ) ?: (
                            "实际结构名：" +
                                MusicExporter
                                    .effectiveStructureName(
                                        optionsFor(16),
                                    ) +
                                if (structureNameText.isBlank()) {
                                    "（空=按曲名智能生成）"
                                } else {
                                    ""
                                }
                            ),
                        color = if (
                            MusicExporter.structureNameError(
                                structureNameText,
                            ) != null
                        ) {
                            WsDanger
                        } else {
                            wsInk(0.75f)
                        },
                        fontSize = 11.sp,
                    )
                    Spacer(Modifier.height(8.dp))
                    Ui2SwitchRow(
                        "背包预置方块",
                        "结构文件不带预置",
                        presetEnabled,
                    ) { presetEnabled = it }
                    if (presetEnabled) {
                        Ui2WsBlockGrid(
                            presetBlockId,
                            cols = when {
                                detailW >= 900.dp -> 5
                                detailW >= 620.dp -> 4
                                else -> 3
                            },
                        ) { presetBlockId = it }
                        Spacer(Modifier.height(12.dp))
                        Text(
                            "格位 $presetSlot",
                            color = WsInk, fontSize = 12.sp,
                            fontWeight = FontWeight.Bold,
                        )
                        Spacer(Modifier.height(6.dp))
                        Ui2WsBackpackGrid(
                            presetBlockId, presetSlot, presetCount,
                        ) { presetSlot = it }
                        Ui2SliderRow(
                            "数量", "$presetCount",
                            presetCount.toFloat(), 1f..64f,
                        ) { presetCount = it.toInt() }
                    }
                }
                index == 4 -> {
                    // 模拟构建门：估算未完/超限时不构建
                    // 模拟器，避免解析+估算+双模拟器多份
                    // 拷贝同帧叠加 OOM；降级明示不闪退。
                    // 模拟器内部构建在 McSimulator*（非本
                    // 文件所有权），这里只决定是否挂载。
                    val simDegrade = when {
                        parsed == null ->
                            "先在 01 选曲并等解析完成，" +
                                "再看模拟器预览"
                        (parsed?.notes?.size ?: 0) >
                            ParsedMidi
                                .LEGACY_DUAL_PARSE_NOTE_LIMIT ->
                            "本曲音符超过工坊上限，模拟器" +
                                "已降级关闭以避免占满内存；" +
                                "播放不受影响"
                        estimating ->
                            "估算完成后再构建模拟器，避免" +
                                "与估算同时占内存"
                        estimate == null ->
                            "估算未完成，模拟器已降级不" +
                                "构建；改设置或换曲后自动重试"
                        estimate?.overLimit == true ->
                            "当前设置超限（" +
                                (estimate?.overLimitReason
                                    ?: "块数或体积超限") +
                                "），模拟器已降级不构建；" +
                                "关叠加、静音声部或换布局" +
                                "后自动恢复"
                        else -> null
                    }
                    if (simDegrade != null) {
                        Text(
                            simDegrade,
                            color = WsOrangeText,
                            fontSize = if (wide) 14.sp else 13.sp,
                        )
                    } else MochiSurface(
                        modifier = Modifier.fillMaxWidth(),
                        shape = Ui2InnerShape,
                        color = Ui2.CardFill,
                        contentColor = Win.TextMain,
                    ) {
                    Box(
                        Modifier.fillMaxWidth()
                            .padding(if (wide) 16.dp else 8.dp),
                    ) {
                        // 预览左右分区需详情够宽，否则每侧竖条裁切
                        if (detailW >= 980.dp) {
                            Row(
                                Modifier.fillMaxWidth(),
                                horizontalArrangement =
                                    Arrangement.spacedBy(12.dp),
                            ) {
                                Box(Modifier.weight(1f)) {
                                    McSimulatorModule(
                                        parsed = parsed,
                                        options = simOptions,
                                        optionsKey = optionsKey,
                                        enterIndex = 4,
                                    )
                                }
                                Box(Modifier.weight(1f)) {
                                    McSimulator3DModule(
                                        parsed = parsed,
                                        options = simOptions,
                                        optionsKey = optionsKey,
                                        enterIndex = 5,
                                    )
                                }
                            }
                        } else {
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
                    }
                }

                index == 5 && method ==
                    Ui2PipelineMethod.FUNCTION_MULTI -> {
                    // 06 多选批量：只显多选控件，
                    // 单选控件一律不出现。
                    Text(
                        "已勾选 " +
                            "${batchSongs().size} 首，" +
                            "一次注入同一份存档副本。每首" +
                            "各自曲名、指令名和文件拆分；" +
                            "声部/移调按原曲，不带当前混音。",
                        color = WsOrangeText,
                        fontSize = 12.sp,
                    )
                    Spacer(Modifier.height(8.dp))
                    if (batchSongs().size < 2) {
                        Text(
                            "已勾选 ${batchSongs().size} 首，" +
                                "批量至少勾选 2 首。去 01 勾选，" +
                                "可搜索、全选、反选；勾回 1 首" +
                                "自动切单首注入。",
                            color = WsInk,
                            fontSize = 13.sp,
                            fontWeight = FontWeight.SemiBold,
                        )
                        Spacer(Modifier.height(8.dp))
                        Ui2PrimaryButton(
                            "去 01 勾选",
                            Modifier.fillMaxWidth(),
                        ) { expanded = 0 }
                    } else {
                        Row(Modifier.fillMaxWidth()) {
                            Text(
                                "已选 ${batchSongs().size} 首",
                                color = WsInk,
                                fontSize = 14.sp,
                                fontWeight = FontWeight.Bold,
                                modifier = Modifier.weight(1f),
                            )
                            Text(
                                "共约 ${batchTotalFiles()} 个文件",
                                color = WsInk,
                                fontSize = 14.sp,
                                fontWeight = FontWeight.Bold,
                            )
                        }
                        batchWarning()?.let { warning ->
                            Spacer(Modifier.height(6.dp))
                            Text(
                                warning,
                                color = WsWarn,
                                fontSize = 12.sp,
                                fontWeight = FontWeight.SemiBold,
                            )
                        }
                        Spacer(Modifier.height(8.dp))
                        // 三档智能+自定义（按勾选总复杂度）
                        Ui2SplitModePicker(
                            noteCount = batchSongs()
                                .sumOf { it.noteCount },
                            durationTicks = batchSongs()
                                .maxOfOrNull {
                                    (it.duration * 20).toInt()
                                } ?: 0,
                            mode = bucketSplitMode,
                            cap = bucketLineCap,
                            ink = WsInk,
                            dim = wsInk(0.75f),
                            warn = WsWarn,
                            fieldFill = WsFieldFill,
                            onSelect = { mode, cap ->
                                selectSplitMode(mode, cap)
                            },
                            onEffectiveCap = {
                                applyEffectiveSplitCap(it)
                            },
                        )
                        for (item in batchSongs()) {
                            val split = batchSplit(item)
                            Spacer(Modifier.height(8.dp))
                            Column(
                                Modifier.fillMaxWidth()
                                    .background(
                                        wsInk(0.08f),
                                        Ui2CardShape,
                                    ).padding(12.dp),
                            ) {
                                Row(
                                    verticalAlignment =
                                        Alignment.CenterVertically,
                                ) {
                                    DuetCheckToggle(
                                checked = true,
                                description = "取消勾选" + batchTitle(item),
                                enabled = !exporting,
                                onCheckedChange = { setBatchIds(
                                                    batchIds - item.id,
                                                ) },
                            )
                                    Column(Modifier.weight(1f)) {
                                        Text(
                                            batchTitle(item),
                                            color = WsInk,
                                            fontSize = 14.sp,
                                            fontWeight =
                                                FontWeight.SemiBold,
                                            maxLines = 1,
                                            overflow =
                                                TextOverflow.Ellipsis,
                                        )
                                        Text(
                                            item.subtitleFor(
                                                displayTitle(item),
                                            ) + " · 约 " +
                                                "${split.fileCount} 个文件" +
                                                "（${split.bucketCount} 桶）",
                                            color = wsInk(0.75f),
                                            fontSize = 11.sp,
                                            maxLines = 1,
                                        )
                                    }
                                }
                                Spacer(Modifier.height(8.dp))
                                Text(
                                    "曲名（活动栏显示）",
                                    color = wsInk(0.8f),
                                    fontSize = 11.sp,
                                    fontWeight = FontWeight.Bold,
                                )
                                MochiTextField(
                                    value = batchTitle(item),
                                    onValueChange = { value ->
                                        val key = "song:" + item.id
                                        sourceNameEdits =
                                            if (value ==
                                                displayTitle(item)
                                            ) {
                                                sourceNameEdits - key
                                            } else {
                                                sourceNameEdits +
                                                    (key to value)
                                            }
                                    },
                                    modifier =
                                        Modifier.fillMaxWidth(),
                                    placeholder = displayTitle(item),
                                    singleLine = true,
                                    clearButton = false,
                                    textStyle = TextStyle(
                                        color = WsInk,
                                        fontSize = 14.sp,
                                    ),
                                    colors =
                                        MochiTextFieldDefaults.colors(
                                            container = WsFieldFill,
                                            content = WsInk,
                                            placeholder = wsInk(0.75f),
                                            cursor = WsInk,
                                            icon = wsInk(0.75f),
                                            supporting = wsInk(0.75f),
                                        ),
                                )
                                Spacer(Modifier.height(8.dp))
                                Text(
                                    "指令名（/function 后面填这个）",
                                    color = wsInk(0.8f),
                                    fontSize = 11.sp,
                                    fontWeight = FontWeight.Bold,
                                )
                                MochiTextField(
                                    value = batchCommandInput(item),
                                    onValueChange = { value ->
                                        val key = "song:" + item.id
                                        // 允许删空：空状态存
                                        // 起来不回填默认，生成
                                        // 时才用默认函数名
                                        sourceCommandEdits =
                                            sourceCommandEdits +
                                                (key to value)
                                        if (value.isBlank() ||
                                            McPlaysoundScan
                                                .customCommandNameError(
                                                    value,
                                                ) == null
                                        ) {
                                            // 持久化空状态：
                                            // 键存在且为空 =
                                            // 已清空，区别于
                                            // 未设置（无键）
                                            context
                                                .getSharedPreferences(
                                                    "workshop",
                                                    Context.MODE_PRIVATE,
                                                ).edit().putString(
                                                    "trackCommand:" +
                                                        item.id,
                                                    value,
                                                ).apply()
                                        }
                                    },
                                    modifier =
                                        Modifier.fillMaxWidth(),
                                    placeholder =
                                        McPlaysoundScan
                                            .sanitizeOutputName(
                                                batchTitle(item),
                                                "playsound",
                                            ),
                                    singleLine = true,
                                    clearButton = false,
                                    textStyle = TextStyle(
                                        color = WsInk,
                                        fontSize = 14.sp,
                                    ),
                                    colors =
                                        MochiTextFieldDefaults.colors(
                                            container = WsFieldFill,
                                            content = WsInk,
                                            placeholder = wsInk(0.75f),
                                            cursor = WsInk,
                                            icon = wsInk(0.75f),
                                            supporting = wsInk(0.75f),
                                        ),
                                )
                                val effectiveCommand =
                                    batchCommand(item)
                                val helperError = when {
                                    effectiveCommand == "batch" ||
                                        Regex(
                                            "batch_[0-9a-f]{6}",
                                        ).matches(
                                            effectiveCommand,
                                        ) ->
                                        "指令名 $effectiveCommand " +
                                            "是批量合并保留名，" +
                                            "改曲名或指令名。"
                                    else -> batchSongs()
                                        .firstOrNull { other ->
                                            other.id != item.id &&
                                                batchCommand(other) ==
                                                effectiveCommand
                                        }?.let { other ->
                                            "指令名 /function " +
                                                "$effectiveCommand " +
                                                "与《${batchTitle(other)}》" +
                                                "重复，改其中一首。"
                                        }
                                }
                                Text(
                                    helperError
                                        ?: batchStoredCommand(item)
                                            ?.let {
                                                when {
                                                    it.isBlank() ->
                                                        "已清空，生成时用" +
                                                            "默认函数名 " +
                                                            "/function " +
                                                            effectiveCommand +
                                                            "_内容哈希" +
                                                            "（防同名）"
                                                    McPlaysoundScan
                                                        .customCommandNameError(
                                                            it,
                                                        ) != null ->
                                                        McPlaysoundScan
                                                            .customCommandNameError(
                                                                it,
                                                            )
                                                    else ->
                                                        commandDuplicateError(
                                                            it,
                                                            selfSongId =
                                                                item.id,
                                                        ) ?: "将原样生成 " +
                                                            "/function " +
                                                            effectiveCommand
                                                }
                                            }
                                        ?: "已自动填好；不改带内容哈希防同名",
                                    color = if (helperError != null) {
                                        WsDanger
                                    } else {
                                        wsInk(0.75f)
                                    },
                                    fontSize = 11.sp,
                                )
                                split.warning?.let { warning ->
                                    Text(
                                        warning,
                                        color = WsWarn,
                                        fontSize = 11.sp,
                                    )
                                }
                            }
                        }
                        Spacer(Modifier.height(10.dp))
                        if (exporting) {
                            Text(
                                stage,
                                color = wsInk(0.85f),
                                fontSize = 12.sp,
                            )
                            Spacer(Modifier.height(6.dp))
                        }
                        Ui2PrimaryButton(
                            "批量函数注入 ${batchSongs().size} 首到存档",
                            Modifier.fillMaxWidth(),
                            enabled = !exporting &&
                                batchWarning()?.let {
                                    "重复" !in it &&
                                        "保留名" !in it &&
                                        !("指令名" in it &&
                                            "文件" !in it)
                                } != false,
                        ) {
                            pendingInjectKind =
                                Ui2ExportKind.BATCH_INJECT_FUNCTION
                            onPickSave()
                        }
                        Text(
                            "点按钮选一个存档 → 确认 → 自动" +
                                "把勾选的歌全部注入生成一份" +
                                "副本，原存档不动。进世界分别" +
                                "输入每首的 /function 指令名播放。",
                            color = wsInk(0.75f),
                            fontSize = 11.sp,
                        )
                        // 批量完成紧凑卡：此前多选分支无
                        // 回执挂载，保存框取消后无再次
                        // 分享/保存入口只能整批重跑（夜审P1）
                        visibleReceipt?.let { done ->
                            Spacer(Modifier.height(12.dp))
                            Text(
                                done.headline,
                                color = WsInk,
                                fontSize = 15.sp,
                                fontWeight = FontWeight.ExtraBold,
                            )
                            if (visibleReceiptStale) {
                                Text(
                                    "参数已改 · 需重新生成：" +
                                        "下面是生成时实况，" +
                                        "重新点主按钮才按" +
                                        "新参数生成。",
                                    color = WsWarn,
                                    fontSize = 12.sp,
                                    fontWeight = FontWeight.Bold,
                                )
                            }
                            Text(
                                "文件已生成；保存/分享成功才算" +
                                    "落到你手里，取消后可用下方" +
                                    "再次保存/分享。",
                                color = wsInk(0.65f),
                                fontSize = 11.sp,
                            )
                            Text(
                                done.detail,
                                color = wsInk(0.75f),
                                fontSize = 12.sp,
                            )
                            visibleLastExport?.let {
                                (file, name, _) ->
                                Spacer(Modifier.height(8.dp))
                                Ui2PrimaryButton(
                                    "分享 $name",
                                    Modifier.fillMaxWidth(),
                                    enabled = !exporting &&
                                        !archiveBusy,
                                ) {
                                    shareExportFile(file, name)
                                }
                                Spacer(Modifier.height(8.dp))
                                Ui2GhostButton(
                                    "再次保存 $name",
                                    Modifier.fillMaxWidth(),
                                    enabled = !exporting &&
                                        !archiveBusy,
                                ) {
                                    if (file.isFile &&
                                        file.length() > 0
                                    ) {
                                        handOffExport(file, name)
                                    } else {
                                        lastExport = null
                                        status = "导出缓存已" +
                                            "不存在，请重新生成"
                                        statusError = true
                                    }
                                }
                            }
                        }
                    }
                }
                else -> {
                    // 06 单选/行为包/存档来源，或 07
                    // 塔/世界/结构：只显当前方式控件。
                    val functionMode = index == 5
                    // 导出/注入（推倒重做）：只显示当前
                    // 来源的一套——一份自定义名、一个预览、
                    // 主按钮、回执卡；非当前来源不混排。
                    val isSongSource =
                        sourceKind == Ui2SourceKind.SONG
                    val archiveEntry = selectedArchiveEntry
                    val archiveScan = selectedArchiveScan
                    val sourceReady = if (isSongSource) {
                        song != null && parsed != null
                    } else {
                        archiveEntry != null &&
                            archiveScan != null &&
                            archiveScan.playsoundCount > 0
                    }
                    Text(
                        if (isSongSource) {
                            "来源：工坊所选歌「${displayTitle(song)}」"
                        } else {
                            "来源：存档已有音乐" +
                                (archiveEntry?.let {
                                    " · ${it.name}"
                                } ?: "（还没导入存档）")
                        },
                        color = WsInk,
                        fontSize = if (wide) 14.sp else 13.sp,
                        fontWeight = FontWeight.Bold,
                    )
                    Text(
                        when (method) {
                            Ui2PipelineMethod.FUNCTION_PACK ->
                                "只导出 .mcpack，" +
                                    "不注入存档。进游戏启用后" +
                                    "输入 /function 指令名播放。"
                            Ui2PipelineMethod.ARCHIVE_MUSIC ->
                                "识别存档里的" +
                                    "歌，转换注入存档副本。"
                            Ui2PipelineMethod.TOWER_INJECT ->
                                "命令方块塔注入" +
                                    "已有存档副本。"
                            Ui2PipelineMethod.WORLD ->
                                "新建世界，塔已" +
                                    "预生成按按钮即播。"
                            Ui2PipelineMethod.STRUCTURE ->
                                ".mcstructure，" +
                                    "勾多首自动批量打包。"
                            else -> if (batchSongs().size == 1) {
                                "已勾选 1 首，" +
                                    "注入存档副本，/function 播放。"
                            } else {
                                "把工坊所选歌注入" +
                                    "存档副本，/function 播放，" +
                                    "/function 指令名_stop 停止。"
                            }
                        },
                        color = wsInk(0.8f),
                        fontSize = 12.sp,
                    )
                    Spacer(Modifier.height(8.dp))
            // 来源由开局方式定死，不显来源选择器。
            // 实时预览：与注入同一批 effectiveNotes
            // （移调/静音/音色/叠加/来源跟随），pitch
            // 直算不折叠、居中，发声用真实音色包采样
            // （不可用才合成回退并明示）。播放/暂停/
            // 拖动；改参数自动停清会话，防旧参数冒充。
            run {
                val previewPlaying by CorePlayer
                    .gamePreviewPlaying.collectAsState()
                val previewPaused by CorePlayer
                    .gamePreviewPaused.collectAsState()
                val previewPreparing by CorePlayer
                    .gamePreviewPreparing.collectAsState()
                val previewProgress by CorePlayer
                    .gamePreviewProgress.collectAsState()
                val previewTimbre by CorePlayer
                    .gamePreviewTimbreLabel.collectAsState()
                val previewActive = previewPlaying ||
                    previewPaused || previewPreparing
                var previewScrub by remember {
                    mutableStateOf<Float?>(null)
                }
                // 参数指纹补全：旧版漏混音台静音/独奏/
                // 通道音量/当前播放曲（mixerApplies 随
                // 它变）与扫描结果身份，改这些旧预览
                // 照播冒充新效果。
                val previewKey = listOf(
                    sourceKindName, song?.id,
                    System.identityHashCode(parsed),
                    soundOverrides, mutedVoices,
                    layerEnabled, layerSound, mixerApplies,
                    if (mixerApplies) mutedChannels
                    else emptySet(),
                    if (mixerApplies) soloChannels
                    else emptySet(),
                    if (mixerApplies) channelUserVolumes
                    else emptyMap(),
                    if (mixerApplies) transpose else 0,
                    if (mixerApplies) currentSong?.id
                    else null,
                    selectedArchivePath,
                    System.identityHashCode(
                        selectedArchiveScan,
                    ),
                )
                LaunchedEffect(previewKey) {
                    if (CorePlayer.gamePreviewActive) {
                        CorePlayer.stopGamePreview()
                    }
                    previewScrub = null
                }
                DisposableEffect(Unit) {
                    onDispose { CorePlayer.stopGamePreview() }
                }
                // 游戏音色 → GM 真实采样：MC harp 本体
                // 钢琴类、bell 钟琴类、bass 原声贝斯；
                // 旧版 flute→41 小提琴、bell→8 钢片琴、
                // bass→33 电贝斯全偏。与 iOS 逐项一致。
                fun programFor(sound: Sound): Int =
                    when (sound) {
                        Sound.HARP -> 0
                        Sound.BASS -> 32
                        Sound.GUITAR -> 24
                        Sound.FLUTE -> 73
                        Sound.BELL -> 9
                        Sound.DRUMS -> 0
                    }
                // 存档鼓件 bd/snare/hat+pitch → GM 鼓
                // 音高（drumMap 逆查最近档；旧版不在
                // Sound 里全落 harp 高音）。
                fun drumMidiFor(
                    name: String, pitch: Double,
                ): Int? {
                    val table = mapOf(
                        "bd" to listOf(
                            0.8 to 41, 0.9 to 43, 1.0 to 36,
                            1.1 to 47, 1.2 to 48, 1.3 to 50,
                        ),
                        "snare" to listOf(
                            0.8 to 39, 1.0 to 38,
                        ),
                        "hat" to listOf(
                            0.6 to 49, 0.65 to 57, 0.7 to 37,
                            0.8 to 46, 0.85 to 51, 0.9 to 44,
                            1.0 to 42, 1.2 to 54,
                        ),
                    )
                    return table[name]?.minByOrNull {
                        kotlin.math.abs(it.first - pitch)
                    }?.second
                }
                val previewTitle = if (
                    sourceKind == Ui2SourceKind.SONG
                ) {
                    currentSourceName()
                } else {
                    selectedArchiveScan?.title
                        ?: "选存档识别后可预览"
                }
                // 音域只随解析/移调变：播放重组不全曲扫描
                val previewRange = remember(
                    parsed, sourceKind, mixerApplies,
                    transpose, selectedArchiveScan,
                ) {
                if (
                    sourceKind == Ui2SourceKind.SONG
                ) {
                    val midis = parsed?.notes
                        ?.filter { it.sound != Sound.DRUMS }
                        ?.map { it.midi }.orEmpty()
                    val shift = if (mixerApplies) {
                        transpose
                    } else {
                        0
                    }
                    if (midis.isEmpty()) {
                        "先选一首歌"
                    } else {
                        "音域 MIDI " +
                            "${(midis.min() + shift).coerceIn(0, 127)}" +
                            "–${(midis.max() + shift).coerceIn(0, 127)}" +
                            " · pitch 直算不折叠 · 移调 $shift"
                    }
                } else {
                    "来源：存档已有音乐 · " +
                        "${selectedArchiveScan?.playsoundCount ?: 0} 音"
                }
                }
                MochiSurface(
                    modifier = Modifier.fillMaxWidth(),
                    shape = Ui2InnerShape,
                    color = Ui2.CardFill,
                    contentColor = Win.TextMain,
                ) {
                    Column(
                        Modifier.fillMaxWidth()
                            .padding(12.dp),
                        verticalArrangement =
                            Arrangement.spacedBy(8.dp),
                    ) {
                        Row(
                            verticalAlignment =
                                Alignment.CenterVertically,
                            horizontalArrangement =
                                Arrangement.spacedBy(8.dp),
                        ) {
                            Text(
                                "实时预览",
                                color = WsInk,
                                fontSize = 14.sp,
                                fontWeight = FontWeight.Bold,
                            )
                            Text(
                                if (previewPreparing) {
                                    "音色包准备中…"
                                } else {
                                    previewTimbre
                                },
                                fontSize = 11.sp,
                                color = Win.TextDim,
                                maxLines = 1,
                                overflow =
                                    TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f),
                            )
                            if (previewActive) {
                                // 热区扩到 44 高（原 padding 4 只有
                                // 约 25dp），按压形变走库默认值
                                // 预览卡是 CardFill（浅色近白），
                                // 白字不可见，改危险色双模式可读
                                DuetTextButton(
                                text = "停止",
                                color = Win.Danger,
                            ) { CorePlayer
                                                .stopGamePreview() }
                            }
                        }
                        Row(
                            verticalAlignment =
                                Alignment.CenterVertically,
                            horizontalArrangement =
                                Arrangement.spacedBy(12.dp),
                        ) {
                            MochiIconButton(
                                onClick = {
                                    when {
                                        previewPlaying ->
                                            CorePlayer
                                                .pauseGamePreview()
                                        previewPaused ||
                                            previewPreparing -> {
                                            if (!CorePlayer
                                                    .resumeGamePreview()
                                            ) {
                                                status =
                                                    "主播放进行中，先暂停再实时预览"
                                                statusError = true
                                            }
                                        }
                                        else -> {
                                            // 预览构建 OOM 降级
                                            // 明示，不闪退
                                            val notes = try {
                                                if (
                                                sourceKind ==
                                                    Ui2SourceKind.SONG
                                            ) {
                                                val current = parsed
                                                if (current == null) {
                                                    emptyList()
                                                } else {
                                                    // 力度按游戏
                                                    // volume 直算：
                                                    // 旧逆公式丢
                                                    // 通道音量/叠加
                                                    MusicExporter
                                                        .effectiveNotes(
                                                            current,
                                                            optionsFor(16),
                                                        ).map { note ->
                                                            CorePlayer
                                                                .GamePreviewNote(
                                                                    tick = note.gameTick,
                                                                    program = programFor(note.sound),
                                                                    midi = note.midi,
                                                                    velocity = (note.volume.coerceIn(0.0, 1.0) * 127)
                                                                        .roundToInt()
                                                                        .coerceIn(1, 127),
                                                                    isDrums = note.sound == Sound.DRUMS,
                                                                )
                                                        }
                                                }
                                            } else {
                                                selectedArchiveScan
                                                    ?.events
                                                    ?.mapNotNull { event ->
                                                        val pitch =
                                                            event.pitch
                                                                ?: return@mapNotNull null
                                                        if (pitch <= 0 ||
                                                            !pitch.isFinite()
                                                        ) {
                                                            return@mapNotNull null
                                                        }
                                                        val velocity =
                                                            ((event.volume ?: 1.0)
                                                                .coerceIn(0.0, 1.0) * 127)
                                                                .roundToInt()
                                                                .coerceIn(1, 127)
                                                        val name = event.sound
                                                            .removePrefix("note.")
                                                        val drum = drumMidiFor(
                                                            name, pitch,
                                                        )
                                                        if (drum != null) {
                                                            return@mapNotNull CorePlayer
                                                                .GamePreviewNote(
                                                                    tick = event.tick.coerceAtLeast(0),
                                                                    program = 0,
                                                                    midi = drum,
                                                                    velocity = velocity,
                                                                    isDrums = true,
                                                                )
                                                        }
                                                        val sound = Sound
                                                            .fromId(name)
                                                        val midi = (
                                                            sound.base +
                                                                12 * kotlin.math.log2(pitch)
                                                            ).roundToInt()
                                                            .coerceIn(0, 127)
                                                        CorePlayer
                                                            .GamePreviewNote(
                                                                tick = event.tick.coerceAtLeast(0),
                                                                program = programFor(sound),
                                                                midi = midi,
                                                                velocity = velocity,
                                                                isDrums = false,
                                                            )
                                                    }.orEmpty()
                                                }
                                            } catch (e: Throwable) {
                                                status =
                                                    "实时预览失败：" +
                                                        wsFailureText(e)
                                                statusError = true
                                                emptyList()
                                            }
                                            if (notes.isEmpty()) {
                                                status = "还没有可预览的音，先选歌或识别存档"
                                                statusError = true
                                            } else if (
                                                !CorePlayer
                                                    .toggleGamePreview(notes)
                                            ) {
                                                status = "主播放进行中，先暂停再实时预览"
                                                statusError = true
                                            }
                                        }
                                    }
                                },
                                size = 48.dp,
                            ) {
                                Text(
                                    if (previewPlaying) {
                                        "❚❚"
                                    } else {
                                        "▶"
                                    },
                                    color = WsInk,
                                    fontSize = 18.sp,
                                    fontWeight = FontWeight.Bold,
                                )
                            }
                            Column(
                                Modifier.weight(1f),
                                verticalArrangement =
                                    Arrangement.spacedBy(4.dp),
                            ) {
                                Text(
                                    previewTitle,
                                    color = WsInk,
                                    fontSize = 13.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    maxLines = 1,
                                    overflow =
                                        TextOverflow.Ellipsis,
                                )
                                Ui2Slider(
                                    value = previewScrub
                                        ?: previewProgress
                                            .coerceIn(0f, 1f),
                                    onValueChange = {
                                        previewScrub = it
                                    },
                                    onValueChangeFinished = {
                                        previewScrub?.let {
                                            CorePlayer
                                                .seekGamePreview(it)
                                        }
                                        previewScrub = null
                                    },
                                    valueRange = 0f..1f,
                                    enabled = previewActive,
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .semantics {
                                            contentDescription =
                                                "实时预览进度"
                                        },
                                )
                                Text(
                                    previewRange,
                                    fontSize = 11.sp,
                                    color = Win.TextDim,
                                    maxLines = 1,
                                    overflow =
                                        TextOverflow.Ellipsis,
                                )
                            }
                        }
                    }
                }
            }
            Spacer(Modifier.height(10.dp))
            // 主按钮跟当前来源：工坊所选歌=选存档注入副本；
            // 存档来源=注入函数并导出该存档副本（未就绪
            // 回 01 导入/扫描）。名字默认填好，06 可改。
            val heroIsSong =
                sourceKind == Ui2SourceKind.SONG
            val heroBusy = exporting || archiveBusy
            // 就绪须含估算完成/有音/指令名合法：旧版
            // 只看 parsed，选完存档确认后才被拦（夜审P2）
            val heroReady = if (heroIsSong) {
                song != null && parsed != null && !heroBusy &&
                    !estimating &&
                    (estimate?.events ?: 0) > 0 &&
                    currentCommandError() == null
            } else {
                selectedArchiveEntry != null &&
                    selectedArchiveScan != null &&
                    (selectedArchiveScan?.playsoundCount ?: 0) > 0 &&
                    !heroBusy &&
                    currentCommandError() == null
            }
            val heroEnabled = !heroBusy
            val heroTitle = when {
                heroBusy -> "正在处理，请稍等"
                heroIsSong && song == null ->
                    "先选一首歌，再注入存档"
                heroIsSong && parseError != null ->
                    "这首歌解析失败，暂不能注入"
                heroIsSong && parsed == null ->
                    "正在解析「${songExportTitle()}」…"
                heroIsSong && estimating ->
                    "正在估算命令数…"
                heroIsSong &&
                    (estimate?.events ?: 0) <= 0 ->
                    "当前设置没有可导出的音"
                heroIsSong &&
                    currentCommandError() != null ->
                    "指令名不合法，先改好再注入"
                heroIsSong &&
                    method ==
                    Ui2PipelineMethod.FUNCTION_PACK ->
                    "导出函数行为包 .mcpack"
                heroIsSong -> if (batchSongs().size == 1) {
                    "函数注入这 1 首"
                } else {
                    "函数注入工坊所选歌"
                }
                !heroIsSong &&
                    currentCommandError() != null ->
                    "指令名重名/不合法，先改好再注入"
                selectedArchiveEntry == null ->
                    "导入存档，扫描已有的歌"
                selectedArchiveScan == null ->
                    "扫描「${selectedArchiveEntry?.name}」"
                (selectedArchiveScan?.playsoundCount ?: 0) == 0 ->
                    "这个存档里没扫到歌"
                else ->
                    "注入「${currentSourceName()}」并导出副本"
            }
            val heroSub = when {
                heroBusy -> stage.ifBlank {
                    "导出/注入进行中"
                }
                heroIsSong && song == null ->
                    "曲库为空，点这里看选曲（01）"
                heroIsSong && parseError != null ->
                    "点这里回 01 选曲查看原因"
                heroIsSong && parsed == null ->
                    "歌曲名已自动填好，06 可改；" +
                        "解析完成点此选存档注入副本"
                heroIsSong && estimating ->
                    "按当前设置估算中，估算完再选存档"
                heroIsSong &&
                    (estimate?.events ?: 0) <= 0 ->
                    "检查声部是否全关了，去 03 打开声部"
                heroIsSong &&
                    currentCommandError() != null ->
                    currentCommandError() ?: ""
                heroIsSong && parseWarning != null ->
                    "⚠ 有解析提示（见 01）· 歌曲名已自动填好，06 " +
                        "可改；点此选存档，确认后注入生成" +
                        "副本（原存档不动）"
                heroIsSong &&
                    method ==
                    Ui2PipelineMethod.FUNCTION_PACK ->
                    "只生成 .mcpack 文件，不选存档、" +
                        "不注入；进游戏启用行为包播放"
                heroIsSong ->
                    "歌曲名已自动填好，06 可改；" +
                        "点此选存档，确认后注入生成副本" +
                        "（原存档不动）"
                !heroIsSong &&
                    currentCommandError() != null ->
                    currentCommandError() ?: ""
                selectedArchiveEntry == null ->
                    "点这里去 01 导入存档压缩包"
                selectedArchiveScan == null ->
                    "点这里去 01 扫描，曲名自动填好"
                (selectedArchiveScan?.playsoundCount ?: 0) == 0 ->
                    "点这里回 01 换一个存档扫描"
                else ->
                    "歌曲名已自动填好，06 可改；" +
                        "点此注入函数并导出存档副本" +
                        "（原存档不动）"
            }
            val heroGuard = remember { Ui2ClickGuard(500L) }
            if (functionMode) {
            MochiSurface(
                modifier = Modifier.fillMaxWidth()
                    .heightIn(min = if (wide) 76.dp else 72.dp)
                    // 选中指示环保留（未选零描边，非装饰边）
                    .border(
                        if (heroReady) 1.5.dp else 0.dp,
                        if (heroReady) {
                            DuetTokens.OrangeIndicator
                        } else {
                            Color.Transparent
                        },
                        Ui2CardShape,
                    )
                    .semantics(mergeDescendants = true) {
                        contentDescription = "$heroTitle。$heroSub"
                    },
                enabled = heroEnabled,
                shape = Ui2CardShape,
                color = if (heroReady) {
                    // 主行动：非 mono 深暖棕/浅橙白字；
                    // mono 深 3A3A3A/浅 2B2B2B 白字
                    Ui2AccentStore.monoOr(
                        if (Win.isDark) {
                            Color(0xFF5A3A28)
                        } else {
                            Color(0xFFB44A24)
                        },
                        Win.isDark, 0x3A3A3A, 0x2B2B2B,
                    )
                } else {
                    Ui2.CardFill
                },
                contentColor = if (heroReady) {
                    Color.White
                } else {
                    Win.TextMain
                },
                onClick = if (heroEnabled) {
                    {
                        if (heroGuard.tryAcquire()) {
                            when {
                                heroReady && heroIsSong &&
                                    method ==
                                    Ui2PipelineMethod
                                        .FUNCTION_PACK -> {
                                    startExport(
                                        Ui2ExportKind
                                            .FUNCTION_PACK,
                                    )
                                }
                                heroReady && heroIsSong -> {
                                    pendingInjectKind =
                                        Ui2ExportKind
                                            .INJECT_FUNCTION
                                    onPickSave()
                                }
                                heroReady && !heroIsSong -> {
                                    selectedArchiveEntry?.let {
                                        injectAndExportArchive(it)
                                    }
                                }
                                else -> {
                                    tab = 0
                                    expanded = 0
                                }
                            }
                        }
                    }
                } else {
                    null
                },
            ) {
                Row(
                    Modifier.fillMaxWidth()
                        .padding(
                            horizontal = 18.dp,
                            vertical = 12.dp,
                        ),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Column(Modifier.weight(1f)) {
                        Text(
                            heroTitle,
                            color = if (heroReady) {
                                Color.White
                            } else {
                                Win.TextMain
                            },
                            fontSize = if (wide) 19.sp else 17.sp,
                            fontWeight = FontWeight.ExtraBold,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Spacer(Modifier.height(3.dp))
                        Text(
                            heroSub,
                            color = if (heroReady) {
                                // 橙字压橙底 1.0:1 白配白同类，改白
                                Color.White.copy(alpha = 0.92f)
                            } else {
                                Win.TextDim
                            },
                            fontSize = 12.sp,
                            maxLines = 3,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                    if (heroEnabled) {
                        Spacer(Modifier.width(10.dp))
                        DuetTextButton(
                                text = "›",
                                color = if (heroReady) {
                                    Color.White
                                } else {
                                    WsInk
                                },
                            ) { songManageExpanded =
                                !songManageExpanded }
                    }
                }
            }
            }
            Spacer(Modifier.height(12.dp))

                    Spacer(Modifier.height(12.dp))
                    Spacer(Modifier.height(8.dp))
                    MochiSurface(
                        modifier = Modifier.fillMaxWidth(),
                        shape = Ui2InnerShape,
                        color = Color.Transparent,
                        contentColor = WsInk,
                        onClick = {
                            songManageExpanded = !songManageExpanded
                        },
                    ) {
                    Row(
                        Modifier.fillMaxWidth()
                            .padding(vertical = 8.dp),
                        verticalAlignment =
                            Alignment.CenterVertically,
                    ) {
                        Text(
                            "管理这首歌",
                            color = WsInk,
                            fontSize = 14.sp,
                            fontWeight = FontWeight.Bold,
                            modifier = Modifier.weight(1f),
                        )
                        Text(
                            if (songManageExpanded) "收起 ⌃"
                            else "展开 ⌄",
                            color = wsInk(0.8f),
                            fontSize = 12.sp,
                            fontWeight = FontWeight.Bold,
                        )
                    }
                    }
                    if (songManageExpanded) {
                    Spacer(Modifier.height(8.dp))
                    Text(
                        "曲名（活动栏显示）",
                        color = wsInk(0.8f),
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Bold,
                    )
                    Spacer(Modifier.height(4.dp))
                    MochiTextField(
                        value = sourceNameEdits[currentSourceKey()]
                            ?: currentSourceDefaultName(),
                        onValueChange = { value ->
                            val key = currentSourceKey()
                            sourceNameEdits =
                                if (value ==
                                    currentSourceDefaultName()
                                ) {
                                    sourceNameEdits - key
                                } else {
                                    sourceNameEdits + (key to value)
                                }
                            copiedPlayCommand = null
                        },
                        modifier = Modifier.fillMaxWidth(),
                        placeholder = "曲名（活动栏显示）",
                        singleLine = true,
                        clearButton = false,
                        textStyle = TextStyle(
                            color = WsInk,
                            fontSize = 14.sp,
                        ),
                        colors = MochiTextFieldDefaults.colors(
                            container = WsFieldFill,
                            content = WsInk,
                            placeholder = wsInk(0.75f),
                            cursor = WsInk,
                            icon = wsInk(0.75f),
                            supporting = wsInk(0.75f),
                        ),
                    )
                    Spacer(Modifier.height(8.dp))
                    Text(
                        "自定义指令名（/function 后面填这个）",
                        color = wsInk(0.8f),
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Bold,
                    )
                    Spacer(Modifier.height(4.dp))
                    MochiTextField(
                        value = currentCommandName(),
                        onValueChange = { value ->
                            val key = currentSourceKey()
                            // 允许删空：空状态存起来不
                            // 回填默认，生成时才用默认
                            // 函数名（currentCustomCommand
                            // 空返回 null 走默认）
                            sourceCommandEdits =
                                sourceCommandEdits +
                                    (key to value)
                            if (key.startsWith("song:") &&
                                (value.isBlank() ||
                                    McPlaysoundScan
                                        .customCommandNameError(
                                            value,
                                        ) == null)
                            ) {
                                // 持久化空状态：键存在且
                                // 为空=已清空，无键=未设置
                                context
                                    .getSharedPreferences(
                                        "workshop",
                                        Context.MODE_PRIVATE,
                                    ).edit().putString(
                                        "trackCommand:" +
                                            key.removePrefix(
                                                "song:",
                                            ),
                                        value,
                                    ).apply()
                            }
                            copiedPlayCommand = null
                        },
                        modifier = Modifier.fillMaxWidth(),
                        placeholder = "自定义指令名",
                        singleLine = true,
                        clearButton = false,
                        textStyle = TextStyle(
                            color = WsInk,
                            fontSize = 14.sp,
                        ),
                        colors = MochiTextFieldDefaults.colors(
                            container = WsFieldFill,
                            content = WsInk,
                            placeholder = wsInk(0.75f),
                            cursor = WsInk,
                            icon = wsInk(0.75f),
                            supporting = wsInk(0.75f),
                        ),
                    )
                    Text(
                        currentCommandError()
                            ?: if (currentCommandCleared()) {
                                "已清空，生成时用默认函数名 " +
                                    "/function " +
                                    currentCommandDefault() +
                                    "（带内容哈希防同名）"
                            } else if (
                                currentCustomCommand() != null
                            ) {
                                "将原样生成 /function " +
                                    currentCommandName() +
                                    "，文件名 " +
                                    currentCommandName() +
                                    ".mcpack"
                            } else {
                                "不改带内容哈希防同名"
                            },
                        color = if (
                            currentCommandError() != null
                        ) {
                            WsDanger
                        } else {
                            wsInk(0.75f)
                        },
                        fontSize = 11.sp,
                    )
                    Spacer(Modifier.height(8.dp))
                    // 文件拆分：三档智能卡+自定义文本框
                    // （滑杆+16chips 退场，单首/批量/曲库共用）
                    Ui2SplitModePicker(
                        noteCount = archiveScan
                            ?.playsoundCount
                            ?: estimate?.events
                            ?: song?.noteCount ?: 0,
                        durationTicks = archiveScan
                            ?.durationTicks
                            ?: ((song?.duration ?: 0.0)
                                * 20).toInt(),
                        mode = bucketSplitMode,
                        cap = bucketLineCap,
                        ink = WsInk,
                        dim = wsInk(0.75f),
                        warn = WsWarn,
                        fieldFill = WsFieldFill,
                        onSelect = { mode, cap ->
                            selectSplitMode(mode, cap)
                        },
                        onEffectiveCap = {
                            applyEffectiveSplitCap(it)
                        },
                    )
                    }
                    if (functionMode) {
                    Spacer(Modifier.height(6.dp))
                    // 预览与生成同源：实际函数名带内容
                    // 哈希，改名立刻重算，不拿净化名冒充。
                    if (!sourceReady) {
                        Text(
                            if (isSongSource) {
                                if (song == null) {
                                    "先在 01 选一首歌"
                                } else if (parseError != null) {
                                    "这首歌解析失败，暂不能生成"
                                } else {
                                    "正在解析，解析完显示播放指令"
                                }
                            } else if (archiveEntry == null) {
                                "先在 01 导入存档压缩包"
                            } else if (archiveScan == null) {
                                "先在 01 扫描这个存档"
                            } else {
                                "这个存档里没扫到 playsound 歌"
                            },
                            color = wsInk(0.75f),
                            fontSize = 12.sp,
                        )
                    } else if (previewBase == null) {
                        Text(
                            if (previewErrorState?.first ==
                                previewKey &&
                                previewErrorState != null
                            ) {
                                "指令预览已降级：" +
                                    previewErrorState!!.second +
                                    "；生成时以回执为准"
                            } else if (previewEmpty) {
                                "当前设置没有可生成的音符，" +
                                    "检查声部是否全关了"
                            } else {
                                "播放指令计算中…" +
                                    "（按当前名字与设置）"
                            },
                            color = wsInk(0.75f),
                            fontSize = 12.sp,
                        )
                    } else {
                        Text(
                            "进游戏播放：/function $previewBase",
                            color = WsInk,
                            fontSize = 13.sp,
                            fontWeight = FontWeight.SemiBold,
                        )
                        Text(
                            "停止：/function ${previewBase}_stop" +
                                " · 活动栏显示「" +
                                currentSourceName() + "」" +
                                if (commandStyle ==
                                    CommandStyle.FOLLOW
                                ) {
                                    " · 跟随格式：注入时探测" +
                                        "存档平台，指令以回执为准"
                                } else {
                                    ""
                                },
                            color = wsInk(0.75f),
                            fontSize = 11.sp,
                        )
                        Spacer(Modifier.height(6.dp))
                        Ui2GhostButton(
                            if (copiedPlayCommand ==
                                "/function $previewBase"
                            ) {
                                "已复制播放指令"
                            } else {
                                "复制播放指令"
                            },
                            Modifier.fillMaxWidth(),
                        ) {
                            copyPlayCommand(
                                "/function $previewBase",
                            )
                        }
                    }
                    Spacer(Modifier.height(10.dp))
                    }
                    if (functionMode && isSongSource &&
                        method ==
                        Ui2PipelineMethod.FUNCTION_PACK
                    ) {
                        Ui2PrimaryButton(
                            "导出函数行为包 .mcpack",
                            Modifier.fillMaxWidth(),
                            enabled = sourceReady && !exporting &&
                                currentCommandError() == null,
                        ) {
                            startExport(
                                Ui2ExportKind.FUNCTION_PACK,
                            )
                        }
                        Text(
                            "只生成 .mcpack 文件，不选存档、" +
                                "不注入",
                            color = wsInk(0.75f),
                            fontSize = 11.sp,
                        )
                    } else if (functionMode && isSongSource) {
                        Ui2PrimaryButton(
                            if (batchSongs().size == 1) {
                                "函数注入这 1 首"
                            } else {
                                "函数注入工坊所选歌"
                            },
                            Modifier.fillMaxWidth(),
                            enabled = sourceReady && !exporting &&
                                currentCommandError() == null,
                        ) {
                            pendingInjectKind =
                                Ui2ExportKind.INJECT_FUNCTION
                            onPickSave()
                        }
                        Text(
                            "点按钮选存档 → 确认 → 自动注入" +
                                "生成副本 → 选保存位置；" +
                                "原存档不动",
                            color = wsInk(0.75f),
                            fontSize = 11.sp,
                        )
                    } else if (functionMode) {
                        Ui2PrimaryButton(
                            "注入函数并导出存档副本",
                            Modifier.fillMaxWidth(),
                            enabled = sourceReady && !archiveBusy &&
                                currentCommandError() == null,
                        ) {
                            archiveEntry?.let {
                                injectAndExportArchive(it)
                            }
                        }
                        Text(
                            "函数写进这个存档的副本并打包" +
                                "导出，原存档不动",
                            color = wsInk(0.75f),
                            fontSize = 11.sp,
                        )
                        if (!sourceReady) {
                            Spacer(Modifier.height(8.dp))
                            Ui2GhostButton(
                                "去 01 导入 / 扫描存档",
                                Modifier.fillMaxWidth(),
                            ) {
                                tab = 0
                                expanded = 0
                            }
                        }
                    }
                    // 完成卡片：只认当前来源的回执。
                    visibleReceipt?.let { done ->
                        Spacer(Modifier.height(12.dp))
                        MochiSurface(
                            modifier = Modifier.fillMaxWidth(),
                            shape = Ui2InnerShape,
                            // 回执跟主题：深色深卡浅字、浅色浅卡深字，
                            // 不再白纸突兀（kotiya 27.8.43）
                            color = WsInnerFill,
                            contentColor = WsInk,
                        ) {
                            Column(
                                Modifier.fillMaxWidth()
                                    .padding(16.dp),
                                verticalArrangement =
                                    Arrangement.spacedBy(4.dp),
                            ) {
                                Text(
                                    done.headline,
                                    color = WsInk,
                                    fontSize = 16.sp,
                                    fontWeight = FontWeight.ExtraBold,
                                )
                                if (visibleReceiptStale) {
                                    Text(
                                        "参数已改 · 需重新生成：" +
                                            "下面是生成时实况，" +
                                            "重新点主按钮才按" +
                                            "新参数生成。",
                                        color = WsWarn,
                                        fontSize = 12.sp,
                                        fontWeight =
                                            FontWeight.Bold,
                                    )
                                }
                                Text(
                                    "文件已生成；保存/分享成功" +
                                        "才算落到你手里，取消后" +
                                        "可用下方再次保存/分享。",
                                    color = wsInk(0.72f),
                                    fontSize = 11.sp,
                                )
                                Text(
                                    "方式：${done.method}",
                                    color = WsInk,
                                    fontSize = 13.sp,
                                    fontWeight = FontWeight.Bold,
                                )
                                Text(
                                    "进游戏表现：${done.inGame}",
                                    color = wsInk(0.85f),
                                    fontSize = 12.sp,
                                )
                                Text(
                                    "来源：${done.sourceLabel}" +
                                        " · 歌曲名「${done.title}」" +
                                        (done.durationText?.let {
                                            " · 时长 $it"
                                        } ?: ""),
                                    color = wsInk(0.75f),
                                    fontSize = 12.sp,
                                )
                                done.playCommand?.let { cmd ->
                                    Text(
                                        "播放指令：$cmd",
                                        color = WsInk,
                                        fontSize = 13.sp,
                                        fontWeight =
                                            FontWeight.SemiBold,
                                    )
                                    Text(
                                        "停止指令：${cmd}_stop",
                                        color = wsInk(0.75f),
                                        fontSize = 12.sp,
                                    )
                                }
                                Text(
                                    "导出了什么文件：" +
                                        done.exportedWhat,
                                    color = wsInk(0.85f),
                                    fontSize = 12.sp,
                                )
                                Text(
                                    "注入了什么内容：" +
                                        done.injectedWhat,
                                    color = wsInk(0.85f),
                                    fontSize = 12.sp,
                                )
                                Text(
                                    "文件名：${done.fileName}" +
                                        (done.sizeText?.let {
                                            " · $it"
                                        } ?: ""),
                                    color = wsInk(0.72f),
                                    fontSize = 11.sp,
                                )
                                Text(
                                    "导出形式：" + done.form,
                                    color = WsInk,
                                    fontSize = 12.sp,
                                )
                                Text(
                                    "导出位置：" + done.location,
                                    color = WsInk,
                                    fontSize = 12.sp,
                                )
                                Text(
                                    "加解密：" + done.encryption,
                                    color = WsInk,
                                    fontSize = 12.sp,
                                )
                                Text(
                                    done.detail,
                                    color = wsInk(0.72f),
                                    fontSize = 11.sp,
                                )
                                visibleLastExport?.let {
                                    (file, name, _) ->
                                    Spacer(Modifier.height(6.dp))
                                    Ui2PrimaryButton(
                                        "分享 $name",
                                        Modifier.fillMaxWidth(),
                                        enabled = !exporting &&
                                            !archiveBusy,
                                    ) {
                                        shareExportFile(file, name)
                                    }
                                    Spacer(Modifier.height(8.dp))
                                    Ui2GhostButton(
                                        "再次保存 $name",
                                        Modifier.fillMaxWidth(),
                                        enabled = !exporting &&
                                            !archiveBusy,
                                    ) {
                                        if (file.isFile &&
                                            file.length() > 0
                                        ) {
                                            handOffExport(file, name)
                                        } else {
                                            lastExport = null
                                            status = "导出缓存已" +
                                                "不存在，请重新生成"
                                            statusError = true
                                        }
                                    }
                                }
                                done.playCommand?.let { cmd ->
                                    Spacer(Modifier.height(8.dp))
                                    Ui2GhostButton(
                                        if (copiedPlayCommand ==
                                            cmd
                                        ) {
                                            "已复制播放指令"
                                        } else {
                                            "复制播放指令"
                                        },
                                        Modifier.fillMaxWidth(),
                                    ) {
                                        copyPlayCommand(cmd)
                                    }
                                }
                            }
                        }
                    }
                    if (!functionMode && isSongSource) {
                      if (method !=
                        Ui2PipelineMethod.STRUCTURE
                      ) {
                        Spacer(Modifier.height(16.dp))
                        Text(
                            "存档加密",
                            color = WsInk,
                            fontSize = if (wide) 14.sp else 13.sp,
                            fontWeight = FontWeight.Bold,
                        )
                        Spacer(Modifier.height(8.dp))
                        Row(
                            Modifier.fillMaxWidth(),
                            horizontalArrangement =
                                Arrangement.spacedBy(8.dp),
                        ) {
                            for ((value, label, desc) in listOf(
                                Triple(
                                    SaveEncryption.DECRYPTED,
                                    "解密存档",
                                    "明文 db · 国际版/通用",
                                ),
                                Triple(
                                    SaveEncryption.ENCRYPTED,
                                    "加密存档",
                                    "网易 db 加密 · 注入沿用原密钥",
                                ),
                            )) {
                                val sel = saveEncryptionExplicit &&
                                    saveEncryption == value
                                MochiSurface(
                                    modifier = Modifier.weight(1f)
                                        .heightIn(min = 48.dp)
                                        // 选中指示环保留（未选零描边，非装饰边）
                                        .border(
                                            if (sel) 1.5.dp
                                            else 0.dp,
                                            if (sel) {
                                                DuetTokens.OrangeIndicator
                                            } else {
                                                Color.Transparent
                                            },
                                            Ui2InnerShape,
                                        ),
                                    enabled = !exporting,
                                    shape = Ui2InnerShape,
                                    color = if (sel) {
                                        WsSelectedFill
                                } else {
                                    WsInnerFill
                                },
                                    contentColor = if (sel) {
                                        WsOnSelected } else { WsInk },
                                    onClick = {
                                        saveEncryptionName =
                                            value.name
                                        saveEncryptionExplicit = true
                                    },
                                ) {
                                    Row(
                                        Modifier.fillMaxWidth()
                                            .padding(
                                                horizontal = 16.dp,
                                                vertical = 8.dp,
                                            ),
                                        verticalAlignment =
                                            Alignment.CenterVertically,
                                    ) {
                                        Column(
                                            Modifier.weight(1f),
                                        ) {
                                            Text(
                                                label,
                                                color = if (sel) {
                                                    WsOnSelected } else { WsInk },
                                                fontSize = if (wide) {
                                                    15.sp
                                                } else {
                                                    14.sp
                                                },
                                                fontWeight =
                                                    FontWeight.Bold,
                                            )
                                            Text(
                                                desc,
                                                color = if (sel) {
                                                    WsOnSelected.copy(alpha = 0.65f) } else { wsInk(0.75f) },
                                                fontSize = 12.sp,
                                            )
                                        }
                                        if (sel) {
                                            Spacer(
                                                Modifier.width(8.dp),
                                            )
                                            MochiSelectionCheck(true)
                                        }
                                    }
                                }
                            }
                        }
                        Spacer(Modifier.height(8.dp))
                        Text(
                            if (saveEncryptionExplicit) {
                                "已显式选择" +
                                    if (saveEncryption ==
                                        SaveEncryption.ENCRYPTED
                                    ) {
                                        "加密存档"
                                    } else {
                                        "解密明文"
                                    } +
                                    "：注入副本按此输出。"
                            } else {
                                "未显式选择：注入副本默认跟随" +
                                    "原存档加密状态，新建世界" +
                                    "默认明文；新建网易世界 zip " +
                                    "如打不开，请改选「加密存档」。" +
                                    "点选上方任一项即按你的选择输出。"
                            },
                            color = wsInk(0.75f),
                            fontSize = 12.sp,
                        )
                      }
                        Spacer(Modifier.height(12.dp))
                        Ui2SwitchRow(
                            "直接导入 MC",
                            "导出后直接进 MC，失败改保存文件",
                            directImportMc,
                        ) { directImportMc = it }
                        Spacer(Modifier.height(12.dp))
                        Text(
                            method.title + if (
                                method ==
                                Ui2PipelineMethod.STRUCTURE &&
                                batchSongs().size >= 2
                            ) {
                                " · 已勾选 " +
                                    "${batchSongs().size} 首自动批量"
                            } else {
                                ""
                            },
                            color = WsInk,
                            fontSize = if (wide) 14.sp else 13.sp,
                            fontWeight = FontWeight.Bold,
                        )
                        Spacer(Modifier.height(8.dp))
                        val kindCols =
                            if (detailW >= 540.dp) 2 else 1
                        val otherKinds = when (method) {
                            Ui2PipelineMethod.TOWER_INJECT ->
                                listOf(Ui2ExportKind.INJECT)
                            Ui2PipelineMethod.WORLD -> listOf(
                                Ui2ExportKind.FLAT_ZIP,
                                Ui2ExportKind.MCWORLD,
                            )
                            Ui2PipelineMethod.STRUCTURE ->
                                listOf(
                                    Ui2ExportKind.STRUCTURE,
                                )
                            else -> emptyList()
                        }
                        Column(
                            verticalArrangement =
                                Arrangement.spacedBy(8.dp),
                        ) {
                            for (row in otherKinds.chunked(kindCols)) {
                                Row(
                                    Modifier.fillMaxWidth(),
                                    horizontalArrangement =
                                        Arrangement.spacedBy(8.dp),
                                ) {
                                    for (kind in row) {
                                        MochiButton(
                                            onClick = {
                                                if (kind ==
                                                    Ui2ExportKind.INJECT
                                                ) {
                                                    pendingInjectKind =
                                                        kind
                                                    onPickSave()
                                                } else if (kind ==
                                                    Ui2ExportKind.STRUCTURE &&
                                                    batchSongs().size >= 2
                                                ) {
                                                    startBatchStructureExport()
                                                } else {
                                                    startExport(kind)
                                                }
                                            },
                                            modifier = Modifier
                                                .weight(1f),
                                            enabled = !exporting,
                                            style =
                                                MochiButtonStyle.Glass,
                                            colors = MochiButtonColors(
                                                container = WsInnerFill,
                                                content = WsInk,
                                                outline =
                                                    Color.Transparent,
                                                pressedContainer =
                                                    wsInk(0.12f),
                                                glow = wsInk(0.12f),
                                                disabledContainer =
                                                    WsInnerFill,
                                                disabledContent =
                                                    wsInk(0.38f),
                                            ),
                                            cornerRadius =
                                                ShellTokens.CornerSmall,
                                            contentPadding =
                                                PaddingValues(
                                                    horizontal = 16.dp,
                                                    vertical = if (wide) {
                                                        16.dp
                                                    } else {
                                                        8.dp
                                                    },
                                                ),
                                        ) {
                                            Ui2WsExportIcon(
                                                kind,
                                                Modifier.size(
                                                    if (wide) 54.dp
                                                    else 46.dp,
                                                ),
                                            )
                                            Column(
                                                Modifier.weight(1f),
                                            ) {
                                                Text(
                                                    if (kind ==
                                                        Ui2ExportKind.STRUCTURE &&
                                                        batchSongs().size >= 2
                                                    ) {
                                                        "结构 .mcstructure" +
                                                            "（批量 " +
                                                            "${batchSongs().size} 首）"
                                                    } else {
                                                        kind.label
                                                    },
                                                    color = WsInk,
                                                    fontSize = if (wide) {
                                                        15.sp
                                                    } else {
                                                        14.sp
                                                    },
                                                    fontWeight =
                                                        FontWeight.Bold,
                                                )
                                                Text(
                                                    if (kind ==
                                                        Ui2ExportKind.STRUCTURE &&
                                                        batchSongs().size >= 2
                                                    ) {
                                                        "每首独立结构文件" +
                                                            "打包 zip，共 " +
                                                            "${batchSongs().size} 个" +
                                                            "文件，逐个结构" +
                                                            "方块加载"
                                                    } else {
                                                        kind.desc
                                                    },
                                                    color = wsInk(0.75f),
                                                    fontSize = 12.sp,
                                                )
                                            }
                                            Text(
                                                "›",
                                                color = WsInk,
                                                fontSize = 20.sp,
                                                fontWeight =
                                                    FontWeight.Bold,
                                            )
                                        }
                                    }
                                    repeat(kindCols - row.size) {
                                        Spacer(Modifier.weight(1f))
                                    }
                                }
                            }
                        }
                    } else if (archiveEntry != null &&
                        (!functionMode ||
                            method ==
                            Ui2PipelineMethod.ARCHIVE_MUSIC)) {
                        // 存档方式步组只有01/02/06，旧条件
                        // !functionMode 使本区永不渲染，
                        // 导出行为包/打包/加解密无入口
                        Spacer(Modifier.height(16.dp))
                        Text(
                            "这个存档的其他操作",
                            color = WsInk,
                            fontSize = if (wide) 14.sp else 13.sp,
                            fontWeight = FontWeight.Bold,
                        )
                        Text(
                            "打包保持进来状态；加密/解密" +
                                "你点了才改，原包不动。",
                            color = wsInk(0.75f),
                            fontSize = 11.sp,
                        )
                        if (method ==
                            Ui2PipelineMethod.ARCHIVE_MUSIC &&
                            (archiveScan?.playsoundCount
                                ?: 0) > 0
                        ) {
                            Spacer(Modifier.height(8.dp))
                            Ui2GhostButton(
                                "导出行为包 .mcpack（不注入）",
                                Modifier.fillMaxWidth(),
                                enabled = !archiveBusy &&
                                    currentCommandError() == null,
                            ) {
                                generateArchiveFunction(
                                    archiveEntry, false,
                                )
                            }
                            Spacer(Modifier.height(8.dp))
                            Ui2GhostButton(
                                "导出行为包+节拍表 zip",
                                Modifier.fillMaxWidth(),
                                enabled = !archiveBusy &&
                                    currentCommandError() == null,
                            ) {
                                generateArchiveFunction(
                                    archiveEntry, true,
                                )
                            }
                        }
                        Spacer(Modifier.height(8.dp))
                        Ui2GhostButton(
                            "导出存档副本（不注入）",
                            Modifier.fillMaxWidth(),
                            enabled = !archiveBusy,
                        ) {
                            archiveAction(archiveEntry, "repackage")
                        }
                        Spacer(Modifier.height(8.dp))
                        Ui2GhostButton(
                            "统一为网易加密",
                            Modifier.fillMaxWidth(),
                            enabled = !archiveBusy,
                        ) {
                            archiveAction(archiveEntry, "encrypt")
                        }
                        Spacer(Modifier.height(8.dp))
                        Ui2GhostButton(
                            "统一为解密明文",
                            Modifier.fillMaxWidth(),
                            enabled = !archiveBusy,
                        ) {
                            archiveAction(archiveEntry, "decrypt")
                        }
                    }
                    if (exporting) {
                        Spacer(Modifier.height(12.dp))
                        val animated by animateFloatAsState(
                            progress,
                            if (ui2MotionEnabled()) {
                                tween(200)
                            } else {
                                androidx.compose.animation
                                    .core.snap()
                            },
                            label = "wsProg",
                        )
                        // 波形进度（完成/减弱动态自动拉直）
                        MochiWavyProgressBar(
                            progress = animated,
                            modifier = Modifier.fillMaxWidth(),
                            color = WsInk,
                            trackColor = wsInk(0.25f),
                        )
                        Spacer(Modifier.height(6.dp))
                        Row(
                            verticalAlignment =
                                Alignment.CenterVertically,
                        ) {
                            Text(
                                stage,
                                color = wsInk(0.9f),
                                fontSize = 12.sp,
                                modifier = Modifier.weight(1f),
                            )
                            Ui2GhostButton("取消导出") {
                                exportJob?.cancel()
                            }
                        }
                    }
                    injectRetry?.takeIf {
                        sourceKind == Ui2SourceKind.SONG
                    }?.let { save ->
                        Spacer(Modifier.height(10.dp))
                        Ui2PrimaryButton(
                            "按警告继续注入 ${save.name}",
                            Modifier.fillMaxWidth(),
                            enabled = !exporting,
                        ) {
                            val retryStarted =
                                if (pendingInjectKind ==
                                    Ui2ExportKind.INJECT &&
                                    batchSongs().size >= 2
                                ) {
                                    startBatchTowerExport(save)
                                } else {
                                    startExport(
                                        pendingInjectKind, save,
                                    )
                                }
                            if (retryStarted) {
                                injectRetry = null
                            }
                        }
                    }
                }
            }
        }
        Column(
            Modifier.fillMaxSize()
                .padding(horizontal = pagePad),
        ) {
            // 顶栏：标题 + 双段胶囊（主按钮唯一生成入口）
            Row(
                Modifier.fillMaxWidth()
                    .padding(
                        top = ShellTokens.TopBarGap,
                        bottom = 12.dp,
                    ),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    currentSourceName(),
                    color = Win.TextMain,
                    fontSize = if (wide) 20.sp else 17.sp,
                    fontWeight = FontWeight.ExtraBold, maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                Spacer(Modifier.width(8.dp))
                // 双段胶囊换桥接分段（果冻滑块+滑选触感，
                // 高 48；窄窗/大字体只缩字号）
                // 页签恒「流水线/导出记录」，窄屏/
                // 大字体只缩字号不改名
                CompositionLocalProvider(
                    LocalDensity provides Density(
                        LocalDensity.current.density,
                        LocalDensity.current.fontScale *
                            when {
                                compactBar && hugeFont -> 0.72f
                                compactBar -> 0.85f
                                hugeFont -> 0.9f
                                else -> 1f
                            },
                    ),
                ) {
                    MochiFilterSegmented(
                        labels = listOf(
                            "流水线", "导出记录",
                        ),
                        selectedIndex = tab.coerceIn(0, 1),
                        onSelect = { tab = it.coerceIn(0, 1) },
                    )
                }
            }

            // 页签按左右位置横滑：记录在右、流水线在左
            val motionTab = ui2MotionEnabled()
            AnimatedContent(
                targetState = tab.coerceIn(0, 1),
                modifier = Modifier.weight(1f).fillMaxWidth(),
                transitionSpec = {
                    if (!motionTab) {
                        EnterTransition.None togetherWith
                            ExitTransition.None
                    } else {
                    val dir = if (targetState > initialState) 1 else -1
                    (fadeIn(tween(200)) + slideInHorizontally(
                        spring(dampingRatio = 0.9f, stiffness = 380f),
                    ) { dir * it / 16 }) togetherWith
                        (fadeOut(tween(150)) + slideOutHorizontally(
                            spring(dampingRatio = 0.95f, stiffness = 520f),
                        ) { -dir * it / 16 })
                    }
                },
                label = "workshopTab",
            ) { currentTab ->
            if (currentTab == 1) {
                Ui2ExportRecords(
                    wide = wide,
                    cols = recordCols,
                    onGoExport = {
                        tab = 0
                        expanded = method.steps.last()
                    },
                )
            } else if (wide) {
                // 宽窗双栏：左步骤轨选步，右详情常开当前步
                // 可全部折叠：expanded=-1 时右栏空态，
                // 不再强制展开一个。
                val detail = expanded.takeIf {
                    it in method.steps
                }
                Row(Modifier.fillMaxSize()) {
                    Column(
                        Modifier.width(railW).fillMaxHeight()
                            .scrollEdgeFadeVertical()
                            .padding(bottom = ShellTokens.PageMargin),
                        verticalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        Ui2PrimaryButton(
                            if (exporting) {
                                "方式 · ${method.title} · 导出中"
                            } else {
                                "方式 · ${method.title} · 换方式"
                            },
                            Modifier.fillMaxWidth(),
                            enabled = !exporting,
                        ) { showMethodPicker = true }
                        for (index in method.steps) {
                            val step = Ui2Steps[index]
                            Ui2StepCard(
                                step = step,
                                summary = summaryFor(index),
                                expanded = false,
                                index = index,
                                selected = detail == index,
                                large = true,
                                onToggle = {
                                    expanded =
                                        if (detail == index) {
                                            -1
                                        } else {
                                            index
                                        }
                                },
                            )
                        }
                        status?.let { Ui2StatusLine(it, statusError) }
                    }
                    Spacer(Modifier.width(16.dp))
                    Column(
                        Modifier.weight(1f).fillMaxHeight()
                            .scrollEdgeFadeVertical()
                            .padding(bottom = ShellTokens.PageMargin),
                    ) {
                        // 详情按步骤轨上下顺序纵滑：选下面的步
                        // 内容从下进、选上面的从上进。
                        if (detail == null) {
                            Text(
                                "全部已折叠，点左侧任一步展开",
                                color = Win.TextDim,
                                fontSize = 13.sp,
                            )
                        }
                        val motionStep = ui2MotionEnabled()
                        AnimatedContent(
                            targetState = detail ?: -1,
                            transitionSpec = {
                                if (!motionStep) {
                                    EnterTransition.None togetherWith
                                        ExitTransition.None
                                } else {
                                val dir = if (
                                    targetState > initialState
                                ) {
                                    1
                                } else {
                                    -1
                                }
                                (fadeIn(tween(200)) +
                                    slideInVertically(
                                        tween(
                                            260,
                                            easing = FastOutSlowInEasing,
                                        ),
                                    ) { dir * it / 16 }) togetherWith
                                    (fadeOut(tween(150)) +
                                        slideOutVertically(
                                            tween(
                                                200,
                                                easing =
                                                    FastOutSlowInEasing,
                                            ),
                                        ) { -dir * it / 16 })
                                }
                            },
                            label = "workshopStep",
                        ) { current ->
                            if (current in Ui2Steps.indices) {
                                Ui2StepCard(
                                    step = Ui2Steps[current],
                                    summary = summaryFor(current),
                                    expanded = true,
                                    index = current,
                                    selected = true,
                                    collapsible = true,
                                    large = true,
                                    animateEnter = false,
                                    onToggle = { expanded = -1 },
                                ) { stepContent(current) }
                            }
                        }
                    }
                }
            } else {
                // 步骤模块卡组保持层叠 -8（27.8.28
                // 定版，手机同口径）：模块头编号+
                // 标题+摘要整行露出，点哪张展开哪张
                // 可全部折叠。
                Column(
                    Modifier.fillMaxSize()
                        .scrollEdgeFadeVertical()
                        .padding(bottom = ShellTokens.PageMargin),
                    verticalArrangement =
                        Arrangement.spacedBy((-8).dp),
                ) {
                    Ui2PrimaryButton(
                        if (exporting) {
                            "方式 · ${method.title} · 导出中"
                        } else {
                            "方式 · ${method.title} · 换方式"
                        },
                        Modifier.fillMaxWidth(),
                        enabled = !exporting,
                    ) { showMethodPicker = true }
                    Spacer(Modifier.height(20.dp))
                    for (index in method.steps) {
                        val step = Ui2Steps[index]
                        val isOpen = expanded == index
                        Ui2StepCard(
                            step = step,
                            summary = summaryFor(index),
                            expanded = isOpen,
                            index = index,
                            onToggle = {
                                expanded = if (isOpen) -1 else index
                            },
                        ) { stepContent(index) }
                    }
                    status?.let {
                        Ui2StatusLine(it, statusError)
                        Spacer(Modifier.height(10.dp))
                    }
                }
            }
            }
        }
    }
}

@Composable
private fun Ui2Stat(label: String, value: String, large: Boolean = false) {
    Column(horizontalAlignment = Alignment.CenterHorizontally) {
        Text(value, color = WsInk,
            fontSize = if (large) 20.sp else 17.sp,
            fontWeight = FontWeight.ExtraBold, maxLines = 1)
        Text(label, color = wsInk(0.75f),
            fontSize = if (large) 12.sp else 11.sp)
    }
}

/** 层叠步骤卡：MochiSurface 容器（彩色渐变+54%压暗罩
 *  保白字对比原样叠在内层），卡头 MochiSurface 按钮
 *  （48 触控下限+按压高光），展开动画原样。 */
@Composable
private fun Ui2StepCard(
    step: Ui2Step,
    summary: String,
    expanded: Boolean,
    index: Int,
    selected: Boolean = false,
    collapsible: Boolean = true,
    large: Boolean = false,
    animateEnter: Boolean = true,
    onToggle: () -> Unit,
    content: (@Composable () -> Unit)? = null,
) {
    MochiSurface(
        modifier = Modifier.fillMaxWidth()
            .then(if (animateEnter) Modifier.ui2Enter(index) else Modifier)
            // 选中指示环保留（未选零描边，非装饰边）
            .border(
                if (selected) 1.5.dp else 0.dp,
                if (selected) {
                    DuetTokens.OrangeIndicator
                } else {
                    Color.Transparent
                },
                Ui2CardShape,
            ),
        shape = Ui2CardShape,
        // 非 mono 浅暖卡/深暖黑；mono 深 404040
        // （叠压暗罩后约 1A1A1A）/浅 EDEDED 灰卡
        color = Ui2AccentStore.monoOr(
            if (Win.isDark) step.color else step.lightColor,
            Win.isDark, 0x404040, 0xEDEDED,
        ),
        contentColor = WsInk,
    ) {
        // 压暗罩只深色保白字对比，浅色实卡不压灰
        if (Win.isDark) {
            Box(Modifier.matchParentSize().background(Ui2.Scrim))
        }
        Column(
            Modifier.padding(
                // 声部铺满：步骤卡内横 padding 24→16，
                // 窄窗 12，给通道卡让宽
                horizontal = if (large) 16.dp else 12.dp,
                vertical = if (large) 12.dp else 10.dp,
            ),
        ) {
            MochiSurface(
                modifier = Modifier.fillMaxWidth(),
                enabled = collapsible,
                shape = Ui2InnerShape,
                color = Color.Transparent,
                contentColor = WsInk,
                onClick = if (collapsible) {
                    { onToggle() }
                } else {
                    null
                },
            ) {
            Row(
                Modifier.fillMaxWidth().padding(vertical = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    step.number,
                    color = if (expanded || selected) {
                        WsOrangeText
                    } else {
                        WsOrangeText
                    },
                    fontSize = 13.sp,
                    fontWeight = FontWeight.ExtraBold,
                )
                Spacer(Modifier.width(8.dp))
                Text(
                    step.title, color = WsInk,
                    fontSize = if (large) 20.sp else 18.sp,
                    fontWeight = FontWeight.ExtraBold, maxLines = 1,
                    fontFamily = FontFamily.Serif,
                )
                Spacer(Modifier.width(8.dp))
                Text(
                    summary,
                    color = wsInk(0.8f),
                    fontSize = 12.sp, maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                if (collapsible) {
                    val chevron by animateFloatAsState(
                        if (expanded || selected) 180f else 0f,
                        if (ui2MotionEnabled()) {
                            spring(
                                dampingRatio = 0.9f,
                                stiffness = 380f,
                            )
                        } else {
                            androidx.compose.animation.core
                                .snap()
                        },
                        label = "stepChevron",
                    )
                    Text(
                        "⌄",
                        color = WsInk, fontSize = 18.sp,
                        fontWeight = FontWeight.Bold,
                        modifier = Modifier.graphicsLayer {
                            rotationZ = chevron
                        },
                    )
                }
            }
            }
            if (content != null) {
                Ui2Expand(expanded) {
                    Spacer(Modifier.height(8.dp))
                    // 深色卡内开关/滑杆/标题强制浅字；
                    // 浅色浅暖卡走深字（Ui2OnDarkCard 内判深浅）
                    Ui2OnDarkCard { content() }
                    // 堆叠重叠 8dp：展开内容底部多留 8，
                    // 不被下一张卡压住，无直角断崖
                    Spacer(Modifier.height(8.dp))
                }
            }
        }
    }
}

@Composable
private fun Ui2ExportRecords(wide: Boolean, cols: Int, onGoExport: () -> Unit) {
    val context = LocalContext.current
    var tick by remember { mutableIntStateOf(0) }
    val records = remember(tick) { ExportHistoryStore.load(context) }
    var confirmClearRecords by remember { mutableStateOf(false) }
    MochiConfirmationDialog(
        visible = confirmClearRecords,
        onDismissRequest = { confirmClearRecords = false },
        title = "清空导出记录？",
        message = "将删除全部 ${records.size} 条导出记录，" +
            "只删记录不删已导出的文件，清空后不能恢复。",
        actions = persistentListOf(
            MochiDialogAction(
                label = "清空记录",
                role = MochiDialogActionRole.Destructive,
            ) {
                ExportHistoryStore.clear(context)
                tick++
            },
            MochiDialogAction(
                label = "取消",
                role = MochiDialogActionRole.Cancel,
            ),
        ),
    )
    // 懒加载：导出记录数无上限，只组合可见行（旧版
    // verticalScroll 全量组合）。卡片不再挂 ui2Enter：
    // 懒加载回收后重进视口会重播入场动画，滚动时逐卡闪入；
    // 页签切换已有 AnimatedContent 承接进入过渡。
    ScrollFadeLazyColumn(
        Modifier.fillMaxSize(),
        contentPadding = PaddingValues(
            bottom = ShellTokens.PageMargin,
        ),
        verticalArrangement = Arrangement.spacedBy(if (wide) 12.dp else 10.dp),
    ) {
        if (records.isEmpty()) {
            item {
            Ui2Card(Modifier.fillMaxWidth()) {
                Text("还没有导出记录", color = Win.TextMain,
                    fontSize = if (wide) 17.sp else 16.sp,
                    fontWeight = FontWeight.Bold)
                Spacer(Modifier.height(12.dp))
                Ui2PrimaryButton("去导出") { onGoExport() }
            }
            }
        } else {
            // 记录卡列数随窗宽（1/2/3），窄窗单列
            items(
                records.withIndex().chunked(cols),
                key = { row -> row.first().index },
            ) { row ->
                Row(
                    Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    for ((_, record) in row) {
                        Ui2Card(Modifier.weight(1f)) {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Column(Modifier.weight(1f)) {
                                    Text(record.fileName, color = Win.TextMain,
                                        fontSize = if (wide) 15.sp else 14.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        maxLines = 2,
                                        overflow = TextOverflow.Ellipsis)
                                    Text(record.kind, color = Win.TextDim,
                                        fontSize = 12.sp)
                                    if (record.detail.isNotBlank()) {
                                        Text(
                                            record.detail,
                                            color = Win.TextDim,
                                            fontSize = 11.sp,
                                            maxLines = 4,
                                            overflow =
                                                TextOverflow.Ellipsis,
                                        )
                                    }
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
                    repeat(cols - row.size) { Spacer(Modifier.weight(1f)) }
                }
            }
            item {
                Ui2GhostButton("清空记录", danger = true) {
                    confirmClearRecords = true
                }
            }
        }
    }
}

// ---------------- 可视化选择组件（程序化 Canvas，无外部素材） ----------------

/** 工坊彩卡内选择卡：MochiSelectFrame（选中同心描边+
 *  回弹放大、未选收小细描边、按压跟手形变、单选无障碍
 *  语义）+ MochiSelectionCheck 勾；内层黑罩/白罩保彩卡
 *  白字对比原样。语法/音色/方块/布局四网格共用此芯。
 *  库无 enabled 参数：禁用时吞点击（现调用方恒启用）。 */
@Composable
private fun Ui2WsPickCard(
    selected: Boolean,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    onClick: () -> Unit,
    content: @Composable () -> Unit,
) {
    MochiSelectFrame(
        selected = selected,
        onClick = { if (enabled) onClick() },
        modifier = modifier,
        cornerRadius = ShellTokens.CornerSmall,
    ) {
        Box(
            Modifier.fillMaxSize()
                .background(
                    if (selected) {
                        WsPickSelectedFill
                    } else {
                        WsInnerFill
                    },
                )
                .padding(horizontal = 4.dp, vertical = 8.dp),
        ) {
            Column(
                Modifier.fillMaxWidth(),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) { content() }
            if (selected) {
                MochiSelectionCheck(
                    true,
                    Modifier.align(Alignment.TopEnd),
                )
            }
        }
    }
}

private fun ui2WsMix(a: Color, b: Color, t: Float): Color = Color(
    red = a.red + (b.red - a.red) * t,
    green = a.green + (b.green - a.green) * t,
    blue = a.blue + (b.blue - a.blue) * t,
    alpha = 1f,
)

/** 方块语义色双态：深色保持亮色，浅色压深保
 * 图形对比（屏障/光源旧浅色压浅卡几乎看不见）。 */
private fun ui2WsBlockBase(blockId: String): Color =
    if (Win.isDark) {
        when (blockId.substringAfter(':')) {
            "structure_block" -> Color(0xFF9B8EC4)
            "command_block" -> Color(0xFFD9822B)
            "chain_command_block" -> Color(0xFF3FA08A)
            "repeating_command_block" -> Color(0xFF6C5BB5)
            "barrier" -> Color(0xFFD8DEE6)
            "light_block" -> Color(0xFFF2C94C)
            "structure_void" -> Color(0xFFE5989B)
            "deny" -> Color(0xFFC0392B)
            "allow" -> Color(0xFF4C9A5B)
            "border_block" -> WsWarn
            else -> Color(0xFF8A94A6)
        }
    } else {
        when (blockId.substringAfter(':')) {
            "structure_block" -> Color(0xFF6B5CA5)
            "command_block" -> Color(0xFFB85E14)
            "chain_command_block" -> Color(0xFF247A66)
            "repeating_command_block" -> Color(0xFF5546A0)
            "barrier" -> Color(0xFF7E8CA3)
            "light_block" -> Color(0xFFB8890F)
            "structure_void" -> Color(0xFFC45B62)
            "deny" -> Color(0xFFA93226)
            "allow" -> Color(0xFF357A45)
            "border_block" -> WsWarn
            else -> Color(0xFF5F6B7A)
        }
    }

/** 等距方块小图：三面明暗 + 确定性像素纹理 + 面徽记。 */
@Composable
private fun Ui2WsBlockIcon(blockId: String, modifier: Modifier = Modifier) {
    val base = ui2WsBlockBase(blockId)
    val kind = blockId.substringAfter(':')
    Canvas(modifier) {
        val w = size.width
        val h = size.height
        fun poly(pts: List<Offset>): Path = Path().apply {
            moveTo(pts[0].x, pts[0].y)
            for (i in 1 until pts.size) lineTo(pts[i].x, pts[i].y)
            close()
        }
        val top = poly(listOf(
            Offset(w * 0.50f, h * 0.04f), Offset(w * 0.94f, h * 0.27f),
            Offset(w * 0.50f, h * 0.50f), Offset(w * 0.06f, h * 0.27f),
        ))
        val left = poly(listOf(
            Offset(w * 0.06f, h * 0.27f), Offset(w * 0.50f, h * 0.50f),
            Offset(w * 0.50f, h * 0.96f), Offset(w * 0.06f, h * 0.73f),
        ))
        val right = poly(listOf(
            Offset(w * 0.50f, h * 0.50f), Offset(w * 0.94f, h * 0.27f),
            Offset(w * 0.94f, h * 0.73f), Offset(w * 0.50f, h * 0.96f),
        ))
        drawPath(top, ui2WsMix(base, Color.White, 0.38f))
        drawPath(left, base)
        drawPath(right, ui2WsMix(base, Color.Black, 0.28f))
        // 像素纹理：种子只由方块 id 决定，同一方块恒定
        var seed = blockId.hashCode()
        fun rnd(): Float {
            seed = seed * 1103515245 + 12345
            return ((seed ushr 16) and 0x7FFF) / 32767f
        }
        listOf(left, right, top).forEach { face ->
            clipPath(face) {
                repeat(26) {
                    val px = rnd() * w
                    val py = rnd() * h
                    val cell = w * 0.09f
                    drawRect(
                        color = if (rnd() > 0.5f) {
                            Color.White.copy(alpha = 0.16f)
                        } else {
                            Color.Black.copy(alpha = 0.16f)
                        },
                        topLeft = Offset(px, py),
                        size = Size(cell, cell * 0.7f),
                    )
                }
            }
        }
        listOf(top, left, right).forEach { face ->
            drawPath(face, Color.Black.copy(alpha = 0.35f),
                style = Stroke(width = w * 0.025f))
        }
        // 右面徽记（中心约 0.72w/0.62h）
        val c = Offset(w * 0.72f, h * 0.62f)
        val r = w * 0.15f
        val ink = Color.White.copy(alpha = 0.92f)
        val lw = w * 0.045f
        when (kind) {
            "barrier" -> {
                drawCircle(Color(0xFFC0392B), r, c)
                drawLine(ink, Offset(c.x - r * 0.7f, c.y + r * 0.7f),
                    Offset(c.x + r * 0.7f, c.y - r * 0.7f), lw,
                    StrokeCap.Round)
            }
            "deny" -> {
                drawLine(ink, Offset(c.x - r, c.y - r),
                    Offset(c.x + r, c.y + r), lw, StrokeCap.Round)
                drawLine(ink, Offset(c.x + r, c.y - r),
                    Offset(c.x - r, c.y + r), lw, StrokeCap.Round)
            }
            "allow" -> {
                drawLine(ink, Offset(c.x - r, c.y),
                    Offset(c.x - r * 0.25f, c.y + r * 0.8f), lw,
                    StrokeCap.Round)
                drawLine(ink, Offset(c.x - r * 0.25f, c.y + r * 0.8f),
                    Offset(c.x + r, c.y - r * 0.8f), lw, StrokeCap.Round)
            }
            "light_block" -> {
                drawCircle(Color.White, r * 0.55f, c)
                for (i in 0 until 8) {
                    val a = i * PI / 4.0
                    val dx = kotlin.math.cos(a).toFloat()
                    val dy = kotlin.math.sin(a).toFloat()
                    drawLine(ink,
                        Offset(c.x + dx * r * 0.8f, c.y + dy * r * 0.8f),
                        Offset(c.x + dx * r * 1.25f, c.y + dy * r * 1.25f),
                        lw, StrokeCap.Round)
                }
            }
            "repeating_command_block" -> {
                drawArc(ink, -40f, 280f, false,
                    topLeft = Offset(c.x - r, c.y - r),
                    size = Size(r * 2, r * 2), style = Stroke(lw,
                        cap = StrokeCap.Round))
                drawLine(ink, Offset(c.x + r * 0.75f, c.y - r * 0.75f),
                    Offset(c.x + r * 1.15f, c.y - r * 0.35f), lw,
                    StrokeCap.Round)
            }
            "chain_command_block" -> {
                drawCircle(ink, r * 0.62f,
                    Offset(c.x - r * 0.45f, c.y), style = Stroke(lw))
                drawCircle(ink, r * 0.62f,
                    Offset(c.x + r * 0.45f, c.y), style = Stroke(lw))
            }
            "structure_void", "border_block", "structure_block" -> {
                drawRect(ink, Offset(c.x - r, c.y - r),
                    Size(r * 2, r * 2), style = Stroke(lw))
                if (kind == "structure_block") {
                    drawRect(ink, Offset(c.x - r * 0.45f, c.y - r * 0.45f),
                        Size(r * 0.9f, r * 0.9f))
                }
            }
            else -> { // command_block 等：终端 >_
                drawLine(ink, Offset(c.x - r, c.y - r * 0.7f),
                    Offset(c.x - r * 0.1f, c.y), lw, StrokeCap.Round)
                drawLine(ink, Offset(c.x - r * 0.1f, c.y),
                    Offset(c.x - r, c.y + r * 0.7f), lw, StrokeCap.Round)
                drawLine(ink, Offset(c.x + r * 0.15f, c.y + r * 0.7f),
                    Offset(c.x + r, c.y + r * 0.7f), lw, StrokeCap.Round)
            }
        }
    }
}

/** 背包预置方块网格：图标 + 名称 + id 后缀，选中描边勾。 */
@Composable
private fun Ui2WsBlockGrid(
    selectedId: String,
    cols: Int,
    onSelect: (String) -> Unit,
) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        for (row in HIDDEN_BLOCK_PRESETS.chunked(cols)) {
            Row(
                Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                for ((id, label) in row) {
                    Ui2WsPickCard(
                        selected = selectedId == id,
                        modifier = Modifier.weight(1f),
                        onClick = { onSelect(id) },
                    ) {
                        Ui2WsBlockIcon(
                            id,
                            Modifier.size(if (cols >= 5) 54.dp else 46.dp),
                        )
                        Spacer(Modifier.height(6.dp))
                        Text(label, color = WsInk, fontSize = 12.sp,
                            fontWeight = FontWeight.Bold, maxLines = 1,
                            overflow = TextOverflow.Ellipsis)
                        Text(id.substringAfter(':'),
                            color = wsInk(0.75f),
                            fontSize = 11.sp, maxLines = 1,
                            overflow = TextOverflow.Ellipsis)
                    }
                }
                repeat(cols - row.size) { Spacer(Modifier.weight(1f)) }
            }
        }
    }
}

/** 背包 36 格可视化选位：选中格放方块图标 + 数量徽。 */
@Composable
private fun Ui2WsBackpackGrid(
    blockId: String,
    slot: Int,
    count: Int,
    onSelect: (Int) -> Unit,
) {
    // 格高跟格宽走（9 列）：宽屏不再扁条、窄屏不再细高条
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        // 格高下限 44 满足热区；格宽 9 列均分，窄窗不足 44 是
        // 网格密度例外（扩宽须减列数改背包布局，见报告保留项）
        val cellH = ((maxWidth - 32.dp) / 9).coerceIn(44.dp, 64.dp)
        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            for (row in (0..35).chunked(9)) {
            Row(
                Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                for (index in row) {
                    val sel = index == slot
                    // 格位：MochiSurface 按压高光，数量徽
                    // MochiBadge（数字滚动），选中描边原样
                    MochiSurface(
                        modifier = Modifier.weight(1f)
                            .height(cellH)
                            // 选中指示环保留（未选零描边，非装饰边）
                            .border(
                                if (sel) 2.dp else 0.dp,
                                if (sel) {
                                    DuetTokens.OrangeIndicator
                                } else {
                                    Color.Transparent
                                },
                                Ui2InnerShape,
                            ),
                        shape = Ui2InnerShape,
                        color = if (sel) {
                            WsPickSelectedFill
                        } else {
                            WsInnerFill
                        },
                        contentColor = WsInk,
                        onClick = { onSelect(index) },
                    ) {
                        Text("$index",
                            color = wsInk(0.75f),
                            fontSize = 11.sp,
                            modifier = Modifier.align(Alignment.TopStart)
                                .padding(start = 4.dp, top = 4.dp))
                        if (sel) {
                            Ui2WsBlockIcon(
                                blockId,
                                Modifier.size(30.dp)
                                    .align(Alignment.Center),
                            )
                            MochiBadge(
                                text = "×$count",
                                modifier = Modifier
                                    .align(Alignment.BottomEnd)
                                    .padding(end = 4.dp, bottom = 4.dp),
                                color = WsSelectedFill,
                                contentColor = WsOnSelected,
                            )
                        }
                    }
                }
            }
            }
        }
    }
}

/** 布局示意：dense 蛇形满铺 / spiral 方螺旋路径。 */
@Composable
private fun Ui2WsLayoutPreview(kind: LayoutKind, modifier: Modifier) {
    Canvas(modifier) {
        val pts = mutableListOf<Offset>()
        if (kind == LayoutKind.DENSE) {
            val cols = 7
            val rows = 4
            for (r in 0 until rows) {
                val xs = if (r % 2 == 0) 0 until cols else cols - 1 downTo 0
                for (cx in xs) {
                    pts += Offset(
                        size.width * (0.08f + 0.84f * cx / (cols - 1)),
                        size.height * (0.14f + 0.72f * r / (rows - 1)),
                    )
                }
            }
        } else {
            // 方螺旋：步长 1,1,2,2,3,3…，中心起步
            var gx = 0
            var gy = 0
            val grid = mutableListOf(0 to 0)
            val dirs = listOf(1 to 0, 0 to 1, -1 to 0, 0 to -1)
            var step = 1
            var d = 0
            while (grid.size < 42) {
                repeat(2) {
                    repeat(step) {
                        gx += dirs[d].first
                        gy += dirs[d].second
                        grid += gx to gy
                    }
                    d = (d + 1) % 4
                }
                step++
            }
            val unit = minOf(size.width, size.height) / 8.4f
            grid.forEach { (x, y) ->
                pts += Offset(
                    size.width / 2 + x * unit,
                    size.height / 2 + y * unit,
                )
            }
        }
        val path = Path().apply {
            moveTo(pts.first().x, pts.first().y)
            pts.drop(1).forEach { lineTo(it.x, it.y) }
        }
        drawPath(path, wsInk(0.75f),
            style = Stroke(width = 2.5f, cap = StrokeCap.Round,
                join = StrokeJoin.Round))
        pts.forEachIndexed { i, p ->
            drawCircle(
                if (i == 0) {
                    Ui2AccentStore.monoOr(
                        Color(0xFFD97757), Win.Accent,
                    )
                } else {
                    WsInk
                },
                radius = if (i == 0) 4.5f else 3f, center = p,
            )
        }
    }
}

@Composable
private fun Ui2WsLayoutGrid(
    selected: LayoutKind,
    wide: Boolean,
    onSelect: (LayoutKind) -> Unit,
) {
    Row(
        Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        val items = listOf(
            Triple(LayoutKind.SPIRAL, "螺旋 spiral",
                "绕边螺旋上升成塔，长曲占地膨胀"),
            Triple(LayoutKind.DENSE, "密集 dense",
                "蛇形满铺紧排，体积≈块数，长曲推荐"),
        )
        for ((kind, label, desc) in items) {
            Ui2WsPickCard(
                selected = selected == kind,
                modifier = Modifier.weight(1f),
                onClick = { onSelect(kind) },
            ) {
                Ui2WsLayoutPreview(
                    kind,
                    Modifier.fillMaxWidth()
                        .height(if (wide) 92.dp else 72.dp),
                )
                Spacer(Modifier.height(6.dp))
                Text(label, color = WsInk,
                    fontSize = if (wide) 15.sp else 14.sp,
                    fontWeight = FontWeight.Bold, maxLines = 1)
                Text(desc, color = wsInk(0.75f),
                    fontSize = 11.sp, maxLines = 2)
            }
        }
    }
}

private fun ui2WsSoundColor(sound: Sound): Color = when (sound) {
    // 音色语义色相保留；浅色压深一档，浅暖卡上波形可读
    Sound.HARP -> if (Win.isDark) Color(0xFFF2C14E) else WsWarn
    Sound.BASS -> if (Win.isDark) Color(0xFF7FB3D5) else Color(0xFF3E7CB1)
    Sound.GUITAR -> if (Win.isDark) Color(0xFFE5989B) else Color(0xFFC65B5B)
    Sound.FLUTE -> if (Win.isDark) Color(0xFF95D5B2) else Color(0xFF2E7D5B)
    Sound.BELL -> if (Win.isDark) Color(0xFFF4D35E) else Color(0xFF8A6D1F)
    Sound.DRUMS -> if (Win.isDark) Color(0xFFB8C0CC) else Color(0xFF6E6258)
}

/** 音色波形：频率/包络按乐器性格程序化绘制。 */
@Composable
private fun Ui2WsWaveIcon(sound: Sound, modifier: Modifier) {
    val color = ui2WsSoundColor(sound)
    Canvas(modifier) {
        val midY = size.height / 2
        val amp = size.height * 0.42f
        val cycles = when (sound) {
            Sound.BASS -> 2.0
            Sound.GUITAR -> 4.0
            Sound.HARP -> 5.0
            Sound.FLUTE -> 6.0
            Sound.BELL -> 9.0
            Sound.DRUMS -> 3.0
        }
        val path = Path()
        val n = 56
        for (i in 0..n) {
            val t = i.toFloat() / n
            val env = when (sound) {
                Sound.FLUTE -> 0.75f + 0.25f * sin(t * PI).toFloat()
                Sound.BASS -> 1f - 0.35f * t
                Sound.BELL -> exp(-2.2f * t)
                else -> exp(-3.2f * t)
            }
            var y = sin(t * cycles * 2 * PI).toFloat() * env
            if (sound == Sound.BELL) {
                y += 0.45f * sin(t * cycles * 5.4 * PI).toFloat() *
                    exp(-4.5f * t)
            }
            if (sound == Sound.GUITAR) {
                y += 0.3f * sin(t * cycles * 4 * PI).toFloat() * env
            }
            val px = t * size.width
            val py = midY - y.coerceIn(-1f, 1f) * amp
            if (i == 0) path.moveTo(px, py) else path.lineTo(px, py)
        }
        drawLine(wsInk(0.25f),
            Offset(0f, midY), Offset(size.width, midY), 1.5f)
        drawPath(path, color, style = Stroke(width = 3f,
            cap = StrokeCap.Round, join = StrokeJoin.Round))
    }
}

/** 音色网格（声部/叠加共用）：波形 + 名称 + 基准音高。 */
@Composable
private fun Ui2WsSoundGrid(selected: Sound, onSelect: (Sound) -> Unit) {
    Row(
        Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        for (s in Sound.entries) {
            if (s == Sound.DRUMS) continue
            Ui2WsPickCard(
                selected = selected == s,
                modifier = Modifier.weight(1f),
                onClick = { onSelect(s) },
            ) {
                Ui2WsWaveIcon(s, Modifier.fillMaxWidth().height(30.dp))
                Spacer(Modifier.height(4.dp))
                Text(s.label, color = WsInk, fontSize = 12.sp,
                    fontWeight = FontWeight.Bold, maxLines = 1)
                Text("MIDI ${s.base}",
                    color = wsInk(0.75f),
                    fontSize = 11.sp, maxLines = 1)
            }
        }
    }
}

/** 语法徽记：跟随=双向箭头，网易=旧终端，国际=地球经纬。 */
@Composable
private fun Ui2WsSyntaxIcon(style: CommandStyle, modifier: Modifier) {
    Canvas(modifier) {
        val w = size.width
        val h = size.height
        val ink = wsInk(0.92f)
        val lw = 3f
        when (style) {
            CommandStyle.FOLLOW -> {
                drawLine(ink, Offset(w * 0.18f, h * 0.34f),
                    Offset(w * 0.78f, h * 0.34f), lw, StrokeCap.Round)
                drawLine(ink, Offset(w * 0.62f, h * 0.18f),
                    Offset(w * 0.80f, h * 0.34f), lw, StrokeCap.Round)
                drawLine(ink, Offset(w * 0.62f, h * 0.50f),
                    Offset(w * 0.80f, h * 0.34f), lw, StrokeCap.Round)
                drawLine(ink, Offset(w * 0.82f, h * 0.68f),
                    Offset(w * 0.22f, h * 0.68f), lw, StrokeCap.Round)
                drawLine(ink, Offset(w * 0.38f, h * 0.52f),
                    Offset(w * 0.20f, h * 0.68f), lw, StrokeCap.Round)
                drawLine(ink, Offset(w * 0.38f, h * 0.84f),
                    Offset(w * 0.20f, h * 0.68f), lw, StrokeCap.Round)
            }
            CommandStyle.NETEASE -> {
                drawRoundRect(ink, Offset(w * 0.10f, h * 0.16f),
                    Size(w * 0.80f, h * 0.68f),
                    cornerRadius = androidx.compose.ui.geometry
                        .CornerRadius(8f, 8f), style = Stroke(lw))
                drawLine(ink, Offset(w * 0.24f, h * 0.36f),
                    Offset(w * 0.42f, h * 0.50f), lw, StrokeCap.Round)
                drawLine(ink, Offset(w * 0.42f, h * 0.50f),
                    Offset(w * 0.24f, h * 0.64f), lw, StrokeCap.Round)
                drawLine(ink, Offset(w * 0.52f, h * 0.66f),
                    Offset(w * 0.76f, h * 0.66f), lw, StrokeCap.Round)
            }
            CommandStyle.INTERNATIONAL -> {
                val c = Offset(w / 2, h / 2)
                val r = minOf(w, h) * 0.40f
                drawCircle(ink, r, c, style = Stroke(lw))
                drawOval(ink, Offset(c.x - r * 0.45f, c.y - r),
                    Size(r * 0.9f, r * 2), style = Stroke(lw * 0.8f))
                drawLine(ink, Offset(c.x - r, c.y),
                    Offset(c.x + r, c.y), lw * 0.8f)
                drawLine(ink, Offset(c.x - r * 0.85f, c.y - r * 0.55f),
                    Offset(c.x + r * 0.85f, c.y - r * 0.55f), lw * 0.7f)
                drawLine(ink, Offset(c.x - r * 0.85f, c.y + r * 0.55f),
                    Offset(c.x + r * 0.85f, c.y + r * 0.55f), lw * 0.7f)
            }
        }
    }
}

/** 语法三档卡：徽记 + 名称 + 真实命令样例小字。 */
@Composable
private fun Ui2WsSyntaxGrid(
    selected: CommandStyle,
    wide: Boolean,
    onSelect: (CommandStyle) -> Unit,
) {
    val items = listOf(
        Triple(CommandStyle.FOLLOW, "跟随格式",
            "zip→网易旧语法 · .mcworld→国际新语法，注入时探测存档"),
        Triple(CommandStyle.NETEASE, "网易旧语法",
            "execute @a ~ ~1.62 ~ playsound note.harp @s ~~~ 1 1 1"),
        Triple(CommandStyle.INTERNATIONAL, "国际新语法",
            "execute as @a at @s positioned ~ ~1.62 ~ run " +
                "playsound note.harp @s ~ ~ ~ 1 1 1"),
    )
    if (wide) {
        Row(
            Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            for ((style, label, sample) in items) {
                Ui2WsPickCard(
                    selected = selected == style,
                    modifier = Modifier.weight(1f),
                    onClick = { onSelect(style) },
                ) {
                    Ui2WsSyntaxIcon(style, Modifier.size(44.dp))
                    Spacer(Modifier.height(6.dp))
                    Text(label, color = WsInk, fontSize = 15.sp,
                        fontWeight = FontWeight.Bold, maxLines = 1)
                    Text(sample, color = wsInk(0.85f),
                        fontSize = 11.sp, maxLines = 3,
                        overflow = TextOverflow.Ellipsis)
                }
            }
        }
    } else {
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            for ((style, label, sample) in items) {
                Ui2WsPickCard(
                    selected = selected == style,
                    modifier = Modifier.fillMaxWidth(),
                    onClick = { onSelect(style) },
                ) {
                    Row(
                        Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Ui2WsSyntaxIcon(style, Modifier.size(38.dp))
                        Spacer(Modifier.width(10.dp))
                        Column(Modifier.weight(1f)) {
                            Text(label, color = WsInk,
                                fontSize = 14.sp,
                                fontWeight = FontWeight.Bold, maxLines = 1)
                            Text(sample,
                                color = wsInk(0.85f),
                                fontSize = 11.sp, maxLines = 2,
                                overflow = TextOverflow.Ellipsis)
                        }
                    }
                }
            }
        }
    }
}

/** 导出格式文件图标：折角文档 + 格式色带 + 用途徽记。 */
@Composable
private fun Ui2WsExportIcon(kind: Ui2ExportKind, modifier: Modifier) {
    val (band, ext) = when (kind) {
        Ui2ExportKind.FLAT_ZIP -> Color(0xFF4C9A5B) to ".zip"
        Ui2ExportKind.MCWORLD -> Color(0xFF3E7CB1) to "世界"
        Ui2ExportKind.STRUCTURE -> Color(0xFF9B8EC4) to "结构"
        Ui2ExportKind.INJECT -> Color(0xFFD9822B) to "注入"
        Ui2ExportKind.FUNCTION_PACK -> Color(0xFF2E7D6B) to "函数"
        Ui2ExportKind.INJECT_FUNCTION -> Color(0xFF7D2E5A) to "注函"
        Ui2ExportKind.BATCH_INJECT_FUNCTION ->
            Color(0xFF423126) to "批量"
    }
    Column(horizontalAlignment = Alignment.CenterHorizontally) {
        Canvas(modifier) {
            val w = size.width
            val h = size.height
            val doc = Path().apply {
                moveTo(w * 0.22f, h * 0.06f)
                lineTo(w * 0.62f, h * 0.06f)
                lineTo(w * 0.82f, h * 0.26f)
                lineTo(w * 0.82f, h * 0.94f)
                lineTo(w * 0.22f, h * 0.94f)
                close()
            }
            drawPath(
                doc,
                if (Win.isDark) {
                    Color.White.copy(alpha = 0.92f)
                } else {
                    Ui2AccentStore.monoOr(Color(0xFFFFFCF7), Color(0xFFF7F7F7))
                },
            )
            // 浅色纸面加暖墨描边，浅暖卡上不糊边
            drawPath(
                doc,
                WsInk.copy(alpha = 0.35f),
                style = Stroke(width = 2f),
            )
            val fold = Path().apply {
                moveTo(w * 0.62f, h * 0.06f)
                lineTo(w * 0.62f, h * 0.26f)
                lineTo(w * 0.82f, h * 0.26f)
                close()
            }
            drawPath(fold, ui2WsMix(band, Color.White, 0.45f))
            drawRect(band, Offset(w * 0.22f, h * 0.62f),
                Size(w * 0.60f, h * 0.20f))
            val ink = Ui2AccentStore.monoOr(Color(0xFF2D2520), Color(0xFF1C1C1E))
            val lw = 3f
            when (kind) {
                Ui2ExportKind.FLAT_ZIP, Ui2ExportKind.FUNCTION_PACK,
                Ui2ExportKind.INJECT_FUNCTION,
                Ui2ExportKind.BATCH_INJECT_FUNCTION -> {
                    // 压缩包拉链齿
                    for (i in 0 until 4) {
                        val y = h * (0.18f + i * 0.11f)
                        drawRect(ink, Offset(w * 0.47f, y),
                            Size(w * 0.10f, h * 0.06f))
                    }
                }
                Ui2ExportKind.MCWORLD, Ui2ExportKind.STRUCTURE -> {
                    // 等距小方块（结构版虚线感用细描边）
                    val c = Offset(w * 0.52f, h * 0.40f)
                    val r = w * 0.17f
                    val cube = Path().apply {
                        moveTo(c.x, c.y - r)
                        lineTo(c.x + r, c.y - r * 0.5f)
                        lineTo(c.x + r, c.y + r * 0.5f)
                        lineTo(c.x, c.y + r)
                        lineTo(c.x - r, c.y + r * 0.5f)
                        lineTo(c.x - r, c.y - r * 0.5f)
                        close()
                    }
                    drawPath(cube, band)
                    drawLine(Color.White, c,
                        Offset(c.x, c.y + r), lw * 0.8f)
                    drawLine(Color.White, c,
                        Offset(c.x - r, c.y - r * 0.5f), lw * 0.8f)
                    drawLine(Color.White, c,
                        Offset(c.x + r, c.y - r * 0.5f), lw * 0.8f)
                }
                Ui2ExportKind.INJECT -> {
                    // 箭头注入存档盒
                    drawLine(band, Offset(w * 0.34f, h * 0.30f),
                        Offset(w * 0.62f, h * 0.30f), lw + 1f,
                        StrokeCap.Round)
                    drawLine(band, Offset(w * 0.50f, h * 0.18f),
                        Offset(w * 0.64f, h * 0.30f), lw + 1f,
                        StrokeCap.Round)
                    drawLine(band, Offset(w * 0.50f, h * 0.42f),
                        Offset(w * 0.64f, h * 0.30f), lw + 1f,
                        StrokeCap.Round)
                    drawRect(ink, Offset(w * 0.34f, h * 0.48f),
                        Size(w * 0.36f, h * 0.08f))
                }
            }
        }
        Text(ext, color = wsInk(0.8f),
            fontSize = 11.sp, fontWeight = FontWeight.Bold, maxLines = 1)
    }
}
