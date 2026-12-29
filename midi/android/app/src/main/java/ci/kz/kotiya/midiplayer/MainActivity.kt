package ci.kz.kotiya.midiplayer

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.OpenableColumns
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import ui.feice.mochi.effect.overscroll.ProvideMochiOverscroll
import ui.feice.mochi.utils.mochiEnableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.systemBarsIgnoringVisibility
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.background
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.Text
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalViewConfiguration
import androidx.compose.ui.platform.ViewConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import ci.kz.kotiya.midiplayer.core2.CoreCoverEngine
import ci.kz.kotiya.midiplayer.core2.CoreLibrary
import ci.kz.kotiya.midiplayer.core2.CoreMidi
import ci.kz.kotiya.midiplayer.core2.CorePlayer
import ci.kz.kotiya.midiplayer.core2.CoreTrack
import ci.kz.kotiya.midiplayer.core2.ZipImportProbe
import ci.kz.kotiya.midiplayer.ui2.Ui2AboutPanel
import ci.kz.kotiya.midiplayer.ui2.Ui2ControlPanel
import ci.kz.kotiya.midiplayer.ui2.Ui2EditorPanel
import ci.kz.kotiya.midiplayer.ui2.Ui2FeaturesEntryButton
import ci.kz.kotiya.midiplayer.ui2.Ui2HelpPanel
import ci.kz.kotiya.midiplayer.ui2.Ui2LibraryPanel
import ci.kz.kotiya.midiplayer.ui2.Ui2LicensePanel
import ci.kz.kotiya.midiplayer.ui2.Ui2Onboarding
import ci.kz.kotiya.midiplayer.ui2.Ui2MixerPanel
import ci.kz.kotiya.midiplayer.ui2.Ui2RollPanel
import ci.kz.kotiya.midiplayer.ui2.Ui2ScorePanel
import ci.kz.kotiya.midiplayer.ui2.Ui2SearchPanel
import ci.kz.kotiya.midiplayer.ui2.Ui2SettingsPanel
import ci.kz.kotiya.midiplayer.ui2.Ui2SoundPanel
import ci.kz.kotiya.midiplayer.ui2.Ui2TracksPanel
import ci.kz.kotiya.midiplayer.ui2.Ui2TransportPanel
import ci.kz.kotiya.midiplayer.ui2.Ui2WorkshopPanel
import kotlinx.collections.immutable.persistentListOf
import ui.feice.mochi.basic.MochiConfirmationDialog
import ui.feice.mochi.basic.MochiDialogAction
import ui.feice.mochi.basic.MochiDialogActionRole
import ui.feice.mochi.basic.MochiToastHost
import ui.feice.mochi.basic.rememberMochiToastState
import ui.feice.mochi.theme.ColorSchemeMode
import ui.feice.mochi.theme.PaletteStyle
import ui.feice.mochi.theme.MochiTheme
import ui.feice.mochi.theme.ThemeController
import ui.feice.mochi.theme.mochiGlassMaterials
import ci.kz.kotiya.midiplayer.ui2.shell.ShellCoverState
import ci.kz.kotiya.midiplayer.ui2.shell.ShellImportActions
import ci.kz.kotiya.midiplayer.ui2.shell.ShellRoot
import ci.kz.kotiya.midiplayer.ui2.shell.Win2Kind
import ci.kz.kotiya.midiplayer.ui2.shell.Win2Manager
import ci.kz.kotiya.midiplayer.ui2.Ui2WallpaperStore
import java.io.File
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * MC音乐工坊安卓入口（全重建集成）：多窗口 ShellRoot + core2 引擎。
 * 旧数据兼容：theme_mode_v2 / desktop_config_v1 / library_aliases /
 * 曲库目录 filesDir/MIDIPlayer 全部沿用旧键。
 */
class MainActivity : ComponentActivity() {
    private var externalUriHandler: ((Uri) -> Unit)? = null
    private var pendingExternalUri: Uri? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        // Mochi 接入规范：super.onCreate 前调用，系统栏全透明
        // 并关闭系统对比度遮罩，图标深浅交 MochiTheme。
        mochiEnableEdgeToEdge()
        super.onCreate(savedInstanceState)
        // 崩溃日志冷启动即接入（install 幂等，设置页
        // 重复调用无-op）：旧版只在设置页 install，
        // 工坊首帧崩溃无日志可查。
        AppLog.install(applicationContext)
        DesktopStore.init(applicationContext)
        Ui2AccentStore.ensureInit(applicationContext)
        // 窗口模糊默认 25 在 DesktopConfig，启动不再强制
        // 写回（否则设置滑杆 0~100 重启即被冲掉）
        Ui2WallpaperStore.ensureInit(applicationContext)
        CorePlayer.init(this)
        pendingExternalUri = extractMidiUri(intent)
        setContent {
            val prefs = remember {
                getSharedPreferences("midi_player", MODE_PRIVATE)
            }
            var themeMode by remember {
                mutableStateOf(
                    runCatching {
                        ThemeMode.valueOf(
                            prefs.getString("theme_mode_v2", null) ?: "SYSTEM",
                        )
                    }.getOrDefault(ThemeMode.SYSTEM),
                )
            }
            AppTheme(themeMode) {
                McApp(
                    initialExternalUri = pendingExternalUri,
                    registerExternalUriHandler = { externalUriHandler = it },
                    themeMode = themeMode,
                    onThemeModeChange = { mode ->
                        themeMode = mode
                        prefs.edit().putString("theme_mode_v2", mode.name).apply()
                    },
                )
            }
        }
    }

    override fun onPause() {
        super.onPause()
        // 退后台立即落断点，不只靠暂停/周期保存。
        CorePlayer.persistResumeNow()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val uri = extractMidiUri(intent) ?: return
        val handler = externalUriHandler
        if (handler != null) handler(uri) else pendingExternalUri = uri
    }

    private fun extractMidiUri(intent: Intent?): Uri? {
        if (intent == null) return null
        return when (intent.action) {
            Intent.ACTION_VIEW -> intent.data
            Intent.ACTION_SEND, Intent.ACTION_SEND_MULTIPLE -> {
                val single = if (Build.VERSION.SDK_INT >= 33) {
                    intent.getParcelableExtra(
                        Intent.EXTRA_STREAM, Uri::class.java,
                    )
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableExtra(Intent.EXTRA_STREAM) as? Uri
                }
                // 多选分享/只带 clipData 的分享兜底取第一个
                single ?: intent.clipData?.takeIf { it.itemCount > 0 }
                    ?.getItemAt(0)?.uri
            }
            else -> null
        }
    }
}

@Composable
private fun AppTheme(themeMode: ThemeMode, content: @Composable () -> Unit) {
    val dark = when (themeMode) {
        ThemeMode.SYSTEM -> isSystemInDarkTheme()
        ThemeMode.LIGHT -> false
        ThemeMode.DARK -> true
    }
    Win.palette = if (dark) WinDarkPalette else WinLightPalette
    // 系统栏图标深浅由 MochiTheme 自动同步（接入规范）。
    // Material 存量对齐 Win：Text/Icon 与其它文件
    // 的 material3 Text/Icon 尚未清完，MaterialTheme 不能删；
    // 但全槽位绑 Win 中性色，不再让未指定槽位吃 M3 默认紫灰
    // （旧版 secondaryContainer/surfaceContainerHigh 即此类）。
    // Mochi 组件走下方非 Monet 橙种子主题，此处只保
    // 存量 Material 表面与 Win 深浅一致。
    val scheme = winMaterialScheme(dark)
    // 断 Monet：非 Monet Light/Dark/System + 套装/
    // 自定义种子（默认陶土橙 B44A24）+ Neutral 中性
    // 色阶（Mochi 0.7.0 枚举 ColorSchemeMode.System/
    // Light/Dark、PaletteStyle.Neutral，源码核对）。
    // 壁纸取色不参与，种子只来自用户套装/自定义色；
    // 换色重建 controller 即时生效，桥接层组件另
    // 显式绑 Win token 双保险。
    val accentSeed = Ui2AccentStore.keyColor
    val mochiController = remember(themeMode, accentSeed) {
        ThemeController(
            colorSchemeMode = when (themeMode) {
                ThemeMode.SYSTEM -> ColorSchemeMode.System
                ThemeMode.LIGHT -> ColorSchemeMode.Light
                ThemeMode.DARK -> ColorSchemeMode.Dark
            },
            keyColor = accentSeed,
            paletteStyle = PaletteStyle.Neutral,
        )
    }
    // 根部 touchSlop 统一约 8dp（系统默认约 18dp 拖动
    // 起步迟滞、滑杆/窗口/列表都像粘手；8dp 列表仍可
    // 接受不误滚）。只覆写 touchSlop，其余委托系统。
    val baseViewConfig = LocalViewConfiguration.current
    val density = LocalDensity.current
    val viewConfig = remember(baseViewConfig, density) {
        object : ViewConfiguration by baseViewConfig {
            override val touchSlop: Float =
                with(density) { 8.dp.toPx() }
        }
    }
    CompositionLocalProvider(
        LocalViewConfiguration provides viewConfig,
    ) {
        MaterialTheme(colorScheme = scheme) {
            MochiTheme(
                controller = mochiController,
                materials = mochiGlassMaterials(),
                content = {
                    // 未设色 Text 继承主题正文色，防 Mochi
                    // 默认黑字压深底（27.8.43 黑字根治）
                    CompositionLocalProvider(
                        LocalContentColor provides Win.TextMain,
                    ) {
                        ProvideMochiOverscroll(content = content)
                    }
                },
            )
        }
    }
}

/**
 * Win 调色板 -> Material colorScheme 全槽映射（存量组件用）。
 * 调用前 Win.palette 已按深浅赋值，故深浅共用同一组 Win 取值，
 * 仅构造器按 dark 选（未列槽位不存在：全部槽位都已指定）。
 */
private fun winMaterialScheme(dark: Boolean): ColorScheme {
    val primary = Win.Accent
    val onPrimary = Win.OnAccent
    val primaryContainer = Win.SelectedBg
    val onPrimaryContainer = Win.SelectedFg
    val secondary = Win.AccentSecondary
    val onSecondary = Win.OnAccentSecondary
    val secondaryContainer = Win.SelectedSoft
    val onSecondaryContainer = Win.TextMain
    val tertiary = Win.Green
    val onTertiary = Win.OnAccent
    val tertiaryContainer = Win.GreenSoft
    val onTertiaryContainer = Win.TextMain
    val background = Win.DisplayBg
    val onBackground = Win.TextMain
    val surface = Win.DialogGlass
    val onSurface = Win.TextMain
    val surfaceVariant = Win.PanelHigh
    val onSurfaceVariant = Win.TextDim
    val inverseSurface = Win.TextMain
    val inverseOnSurface = Win.DisplayBg
    val error = Win.Danger
    val onError = Win.OnAccent
    val errorContainer = Win.CloseHover.copy(alpha = 0.25f)
    val onErrorContainer = Win.Danger
    val outline = Win.ButtonBorder
    val outlineVariant = Win.Border
    val scrim = Color.Black.copy(alpha = 0.5f)
    val surfaceBright = Win.PanelHigh
    val surfaceDim = Win.DisplayBg
    val surfaceContainerLowest = Win.DisplayBg
    val surfaceContainerLow = Win.TitleBar
    val surfaceContainer = Win.MenuBar
    val surfaceContainerHigh = Win.ToolBar
    val surfaceContainerHighest = Win.SelectedBg
    return if (dark) {
        darkColorScheme(
            primary = primary, onPrimary = onPrimary,
            primaryContainer = primaryContainer,
            onPrimaryContainer = onPrimaryContainer,
            inversePrimary = Win.AccentBright,
            secondary = secondary, onSecondary = onSecondary,
            secondaryContainer = secondaryContainer,
            onSecondaryContainer = onSecondaryContainer,
            tertiary = tertiary, onTertiary = onTertiary,
            tertiaryContainer = tertiaryContainer,
            onTertiaryContainer = onTertiaryContainer,
            background = background, onBackground = onBackground,
            surface = surface, onSurface = onSurface,
            surfaceVariant = surfaceVariant,
            onSurfaceVariant = onSurfaceVariant,
            surfaceTint = Color.Transparent,
            inverseSurface = inverseSurface,
            inverseOnSurface = inverseOnSurface,
            error = error, onError = onError,
            errorContainer = errorContainer,
            onErrorContainer = onErrorContainer,
            outline = outline, outlineVariant = outlineVariant,
            scrim = scrim,
            surfaceBright = surfaceBright, surfaceDim = surfaceDim,
            surfaceContainer = surfaceContainer,
            surfaceContainerHigh = surfaceContainerHigh,
            surfaceContainerHighest = surfaceContainerHighest,
            surfaceContainerLow = surfaceContainerLow,
            surfaceContainerLowest = surfaceContainerLowest,
        )
    } else {
        lightColorScheme(
            primary = primary, onPrimary = onPrimary,
            primaryContainer = primaryContainer,
            onPrimaryContainer = onPrimaryContainer,
            inversePrimary = Win.AccentBright,
            secondary = secondary, onSecondary = onSecondary,
            secondaryContainer = secondaryContainer,
            onSecondaryContainer = onSecondaryContainer,
            tertiary = tertiary, onTertiary = onTertiary,
            tertiaryContainer = tertiaryContainer,
            onTertiaryContainer = onTertiaryContainer,
            background = background, onBackground = onBackground,
            surface = surface, onSurface = onSurface,
            surfaceVariant = surfaceVariant,
            onSurfaceVariant = onSurfaceVariant,
            surfaceTint = Color.Transparent,
            inverseSurface = inverseSurface,
            inverseOnSurface = inverseOnSurface,
            error = error, onError = onError,
            errorContainer = errorContainer,
            onErrorContainer = onErrorContainer,
            outline = outline, outlineVariant = outlineVariant,
            scrim = scrim,
            surfaceBright = surfaceBright, surfaceDim = surfaceDim,
            surfaceContainer = surfaceContainer,
            surfaceContainerHigh = surfaceContainerHigh,
            surfaceContainerHighest = surfaceContainerHighest,
            surfaceContainerLow = surfaceContainerLow,
            surfaceContainerLowest = surfaceContainerLowest,
        )
    }
}

/** 保存选择器待落盘请求：源文件 + 建议名 + 记录类型。 */
private data class PendingSave(
    val source: File, val name: String, val kind: String,
    val detail: String = "",
    val recordKey: String = "",
    val onResult: (Boolean, String?) -> Unit = { _, _ -> },
)

private fun sanitizeExportName(raw: String, fallback: String): String {
    val base = raw.substringAfterLast('/').substringAfterLast('\\')
    val cleaned = base.map { c ->
        if (c.code < 0x20 || c in "\\/:*?\"<>|") '_' else c
    }.joinToString("").trim().trim('.').trim()
    if (cleaned.isBlank()) return fallback
    if (cleaned.length <= 120) return cleaned
    val ext = cleaned.substringAfterLast('.', "")
    return if (ext.isNotEmpty() && ext.length <= 10) {
        cleaned.dropLast(ext.length + 1).take(110) + "." + ext
    } else {
        cleaned.take(120)
    }
}

/** 原子拷贝：失败不动目标、不删源，可重试。 */
private fun copyFileAtomically(source: File, target: File) {
    if (!source.isFile) throw java.io.IOException("导出源文件已失效，请重新导出")
    if (target.isDirectory) throw java.io.IOException("目标是文件夹：${target.name}")
    val parent = target.absoluteFile.parentFile
        ?: throw java.io.IOException("目标路径无效")
    if (source.canonicalFile == target.canonicalFile) {
        throw java.io.IOException("目标与源文件相同，已取消")
    }
    val temp = File.createTempFile(".mc-export-", ".tmp", parent)
    try {
        source.inputStream().use { input ->
            java.io.FileOutputStream(temp).use { output ->
                input.copyTo(output, 64 * 1024)
                output.fd.sync()
            }
        }
        try {
            java.nio.file.Files.move(
                temp.toPath(), target.toPath(),
                java.nio.file.StandardCopyOption.REPLACE_EXISTING,
                java.nio.file.StandardCopyOption.ATOMIC_MOVE,
            )
        } catch (_: java.nio.file.AtomicMoveNotSupportedException) {
            java.nio.file.Files.move(
                temp.toPath(), target.toPath(),
                java.nio.file.StandardCopyOption.REPLACE_EXISTING,
            )
        }
    } finally {
        if (temp.exists()) temp.delete()
    }
}

/**
 * 从 zip 流式限读单个条目到内存：声明大小先粗筛、实际
 * 读出字节再把关，超限抛错。条目名只作查找键，永不
 * 拼落盘路径，无 Zip Slip 面。阻塞调用，须 IO 线程。
 */
private fun readZipEntryLimited(
    zipFile: File,
    entryName: String,
    maxBytes: Long,
    tooLargeMessage: String,
): ByteArray {
    java.util.zip.ZipFile(zipFile).use { zip ->
        val entry = zip.getEntry(entryName)
            ?: throw java.io.IOException(
                "压缩包里找不到条目：$entryName",
            )
        require(entry.size < 0 || entry.size <= maxBytes) {
            tooLargeMessage
        }
        val out = java.io.ByteArrayOutputStream()
        val buffer = ByteArray(64 * 1024)
        var total = 0L
        zip.getInputStream(entry).use { input ->
            while (true) {
                val read = input.read(buffer)
                if (read < 0) break
                total += read
                require(total <= maxBytes) { tooLargeMessage }
                out.write(buffer, 0, read)
            }
        }
        return out.toByteArray()
    }
}

/**
 * 把 zip 单个音色条目流式解到 cache 自选临时名（包内
 * 路径只取净化后的文件名，canonical 父目录复验）：
 * 上限与音色库直导入写入硬顶一致（4GB-1），剩余空间
 * 不足先拒；边写边查，失败删半成品。调用方用后删除。
 * 阻塞调用，须 IO 线程。
 */
private fun extractZipEntryToCache(
    cacheDir: File,
    zipFile: File,
    entryName: String,
): File {
    val dir = File(cacheDir, "shared-archives").apply { mkdirs() }
    val safeName = sanitizeExportName(
        entryName.substringAfterLast('/')
            .substringAfterLast('\\'),
        "音色库.sf2",
    )
    val target = File(
        dir,
        System.currentTimeMillis().toString() + "-" + safeName,
    )
    require(target.canonicalFile.parentFile == dir.canonicalFile) {
        "音色条目文件名不合法：$entryName"
    }
    val maxBytes = 4_294_967_295L
    try {
        java.util.zip.ZipFile(zipFile).use { zip ->
            val entry = zip.getEntry(entryName)
                ?: throw java.io.IOException(
                    "压缩包里找不到条目：$entryName",
                )
            require(entry.size < 0 || entry.size <= maxBytes) {
                "音色库文件大小异常，导入已取消"
            }
            val usable = dir.usableSpace
            require(
                entry.size < 0 || usable <= 0 ||
                    entry.size <= usable,
            ) { "存储空间不足，音色库导入已取消" }
            val buffer = ByteArray(256 * 1024)
            var total = 0L
            zip.getInputStream(entry).use { input ->
                target.outputStream().buffered().use { output ->
                    while (true) {
                        val read = input.read(buffer)
                        if (read < 0) break
                        total += read
                        require(total <= maxBytes) {
                            "音色库文件大小异常，导入已取消"
                        }
                        output.write(buffer, 0, read)
                    }
                }
            }
        }
    } catch (e: Exception) {
        target.delete()
        throw e
    }
    return target
}

/** UTF-8 严格解码：坏字节明示拒绝，不替换字符蒙混。 */
private fun decodeUtf8Strict(bytes: ByteArray, label: String): String =
    try {
        Charsets.UTF_8.newDecoder()
            .onMalformedInput(
                java.nio.charset.CodingErrorAction.REPORT,
            )
            .onUnmappableCharacter(
                java.nio.charset.CodingErrorAction.REPORT,
            )
            .decode(java.nio.ByteBuffer.wrap(bytes))
            .toString()
    } catch (_: Exception) {
        throw java.io.IOException(
            "$label 不是有效的 UTF-8 文本。",
        )
    }

private fun CoreTrack.toSong(): Song =
    Song(id = id, title = title, file = file, duration = duration,
        channelCount = channelCount, noteCount = noteCount)

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun McApp(
    initialExternalUri: Uri?,
    registerExternalUriHandler: ((Uri) -> Unit) -> Unit,
    themeMode: ThemeMode,
    onThemeModeChange: (ThemeMode) -> Unit,
) {
    val context = LocalContext.current
    val activity = context as? Activity
    val library = remember {
        CoreLibrary.getInstance(context.applicationContext)
    }
    val tracks by library.tracks.collectAsState()
    val displayTitles by library.displayTitles.collectAsState()
    val state by CorePlayer.state.collectAsState()
    val soundFontStore = remember { CorePlayer.soundFonts() }
    val soundFonts by soundFontStore.entries.collectAsState()
    val scope = rememberCoroutineScope()
    val toast = rememberMochiToastState()
    var errorMessage by remember { mutableStateOf<String?>(null) }
    var syncStatus by remember { mutableStateOf("") }
    var pickerMode by remember { mutableStateOf<PickerMode?>(null) }
    // 开屏引导只首次一遍（27.8.28）：新标记未看过才
    // 自动显示（升级老用户同理只看这一遍），看完/跳过
    // 落盘永久不再自动弹，绝不每次启动都放；之后只有
    // 设置手动重播（replay 不落盘、关闭回设置）。
    val onboardingPrefs = remember {
        context.getSharedPreferences(
            "midi_player", Context.MODE_PRIVATE,
        )
    }
    var showOnboarding by remember {
        mutableStateOf(
            !onboardingPrefs.getBoolean(
                "duet_onboarding_seen_v1", false,
            ),
        )
    }
    // 多选批量导入进度（27.8.24）：已完成/总数+当前文件
    var importProgress by remember {
        mutableStateOf<Triple<Int, Int, String>?>(null)
    }
    var pendingSave by remember { mutableStateOf<PendingSave?>(null) }
    // 外部 Intent 导入确认：其他 App 分享/打开的文件先挂
    // pending 弹确认（Uri + 展示名），确认才走原导入链，
    // 取消/点外关闭不导入。冷启动 initialExternalUri 与
    // onNewIntent 都经 importExternalUri 入口，统一覆盖。
    var pendingExternalImport by remember {
        mutableStateOf<Pair<Uri, String>?>(null)
    }
    var workshopSavePick by remember { mutableStateOf<Pair<File, Long>?>(null) }
    var workshopArchivePick by remember {
        mutableStateOf<Pair<File, Long>?>(null)
    }
    var pickerForArchive by remember { mutableStateOf(false) }
    var followPlayhead by remember { mutableStateOf(true) }
    var fullscreen by remember { mutableStateOf(true) }
    var shellManager by remember { mutableStateOf<Win2Manager?>(null) }
    val configuration = LocalConfiguration.current

    fun openWindow(kind: Win2Kind) {
        shellManager?.open(kind)
    }

    val notificationLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission(),
    ) { /* 拒绝也照常播放 */ }

    fun ensureNotificationPermission() {
        if (Build.VERSION.SDK_INT >= 33 &&
            ContextCompat.checkSelfPermission(
                context, Manifest.permission.POST_NOTIFICATIONS,
            ) != PackageManager.PERMISSION_GRANTED
        ) {
            notificationLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
        }
    }

    fun playTrack(track: CoreTrack) {
        ensureNotificationPermission()
        // 不预记最近播放（失败曲不进最近，核心
        // 解析成功时统一记）
        CorePlayer.playFromLibrary(
            track, tracks,
            resumePosition = library.resumePosition(
                track.id, track.duration,
            ),
        )
    }

    fun importMidiUri(uri: Uri) {
        scope.launch {
            try {
                val result = withContext(Dispatchers.IO) {
                    library.importFromUriWithResult(uri)
                }
                playTrack(result.track)
                toast.show(title =
                    if (result.duplicate) {
                        "已在曲库，未重复导入「" +
                            library.displayTitle(result.track) + "」"
                    } else {
                        "已导入「${library.displayTitle(result.track)}」"
                    },
                )
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                errorMessage = "导入失败：${e.message ?: "未知错误"}"
            }
        }
    }

    fun importMidiFiles(files: List<File>) {
        if (files.isEmpty()) {
            errorMessage = "导入失败：没有选中文件，重新选一次试试"
            return
        }
        scope.launch {
            var first: CoreTrack? = null
            var imported = 0
            var duplicates = 0
            // 逐个回执：新增/重复跳过/失败各一行，不只报总数
            val receipts = mutableListOf<String>()
            // 批量：清临时只一次、逐首不全量 reload，批末统一刷
            withContext(Dispatchers.IO) { library.prepareBatchImport() }
            for ((index, file) in files.withIndex()) {
                importProgress = Triple(index, files.size, file.name)
                try {
                    val result = withContext(Dispatchers.IO) {
                        library.importFromFileWithResult(
                            file, deferReload = true,
                        )
                    }
                    if (first == null) first = result.track
                    if (result.duplicate) {
                        duplicates += 1
                        receipts.add(
                            "已存在跳过：${file.name}（曲库中为「" +
                                library.displayTitle(result.track) + "」）",
                        )
                    } else {
                        imported += 1
                        receipts.add("已导入：${file.name}")
                    }
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    receipts.add(
                        "失败：${file.name}（${e.message ?: "未知错误"}）",
                    )
                }
            }
            importProgress = Triple(files.size, files.size, "")
            withContext(Dispatchers.IO) { library.reload() }
            importProgress = null
            if (first != null) playTrack(first)
            val failed = files.size - imported - duplicates
            if (failed == 0 && duplicates == 0) {
                toast.show(title = "已导入 $imported 首 MIDI")
            } else {
                val shown = receipts.take(50)
                errorMessage = "导入完成：新增 $imported 首、" +
                    "重复跳过 $duplicates 首、失败 $failed 首\n" +
                    shown.joinToString("\n") +
                    if (receipts.size > shown.size) {
                        "\n…还有 ${receipts.size - shown.size} 个未列出"
                    } else {
                        ""
                    }
            }
        }
    }

    fun importSoundFontFile(file: File) {
        scope.launch {
            try {
                val entry = withContext(Dispatchers.IO) {
                    soundFontStore.importFromFile(file)
                }
                CorePlayer.selectSoundFont(entry)
                toast.show(title = "音色库「${entry.name}」已导入，正在启用")
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                errorMessage = "音色库导入失败：${e.message ?: "未知错误"}"
            }
        }
    }

    fun requestSave(
        source: File, name: String, kind: String,
        detail: String = "",
        recordKey: String = "",
        onResult: (Boolean, String?) -> Unit = { _, _ -> },
    ) {
        pendingSave?.let { old ->
            old.source.delete()
            old.onResult(false, "已被新的保存请求取代")
        }
        pendingSave = PendingSave(
            source, sanitizeExportName(name, "导出文件"),
            kind, detail,
            recordKey.ifBlank {
                source.absolutePath + "|" + source.length()
            },
            onResult,
        )
        pickerMode = PickerMode.SAVE
    }

    fun exportSync() {
        scope.launch {
            try {
                val file = withContext(Dispatchers.IO) {
                    val json = LibrarySyncStore.exportJson(
                        context.applicationContext, tracks.map { it.toSong() },
                    )
                    val f = File.createTempFile("library-sync-", ".json", context.cacheDir)
                    try {
                        f.writeText(json, Charsets.UTF_8)
                    } catch (e: Exception) {
                        f.delete()
                        throw e
                    }
                    f
                }
                requestSave(file, librarySyncFileName(), "曲库同步包")
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                syncStatus = "同步包导出失败：${e.message ?: "未知错误"}"
                errorMessage = syncStatus
            }
        }
    }

    suspend fun importSyncText(text: String): String {
            try {
                val report = withContext(Dispatchers.IO) {
                    // 用导入当刻的曲库/音色快照，不用组合期捕获的旧值
                    val merged = LibrarySyncStore.importJson(
                        context.applicationContext,
                        text,
                        library.tracks.value.map { it.toSong() },
                        soundFontStore.entries.value.map { it.id }.toSet(),
                    )
                    // 同步刷新曲目+收藏/最近/别名内存态后再报回执，
                    // 不用 reloadAsync 让 UI 先报完成、后刷新
                    library.reload()
                    merged
                }
                // buildString 逐段拼：旧写法 "a" + if..else.. + if..
                // 会把 warnings 吞进 else 分支，未匹配非空时警告丢失
                syncStatus = buildString {
                    append("导入合并完成：收藏 ${report.favoritesApplied}、")
                    append("播放列表（合并后）${report.playlistsAlive}、")
                    append("每轨音色 ${report.timbresApplied}、")
                    append("播放记忆 ${report.playbackApplied}")
                    if (report.unmatchedSongKeys.isNotEmpty()) {
                        append(
                            "；未能自动应用 ${report.unmatchedSongKeys.size} 首" +
                                "（条目已保留，导入对应文件后生效）",
                        )
                    }
                    if (report.unmatchedTimbreIds.isNotEmpty()) {
                        append(
                            "；本机缺音色库 ${report.unmatchedTimbreIds.size} 个" +
                                "（条目已保留）",
                        )
                    }
                    if (report.warnings.isNotEmpty()) {
                        append("；" + report.warnings.joinToString("；"))
                    }
                }
                toast.show(title = "曲库同步包已导入合并")
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                syncStatus = "同步包导入失败：${e.message ?: "未知错误"}"
                errorMessage = syncStatus
            }
            return syncStatus
    }


    fun importSyncFile(file: File) {
        scope.launch {
            try {
                importSyncText(
                    withContext(Dispatchers.IO) {
                        readLibrarySyncFile(file)
                    },
                )
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                syncStatus = "同步包导入失败：${e.message ?: "未知错误"}"
                errorMessage = syncStatus
            }
        }
    }

    /**
     * 压缩包探包分发：先 ZipImportProbe.probe 按内容路由，
     * 不再一律当 MC 存档丢工坊。MC_WORLD 走工坊存档导入；
     * MIDI 逐条限读走曲库批量导入；音色逐条解到 cache
     * 临时件走音色库 importFromFile（校验/硬顶同直导入）；
     * 同步包逐条限读合并；MIXED 能导的都导并逐项汇报；
     * UNKNOWN 明示拒绝。条目永不按包内路径落盘（只流式
     * 读字节/自选临时名），无 Zip Slip 面。
     */
    suspend fun importZipArchive(file: File, displayName: String) {
        val probe = withContext(Dispatchers.IO) {
            ZipImportProbe.probe(file)
        }
        if (probe.kind == ZipImportProbe.Kind.UNKNOWN) {
            file.delete()
            errorMessage = "无法导入「$displayName」：" +
                (probe.note ?: "压缩包内容无法识别") +
                "。已拒绝导入，没有当作 MC 存档处理。"
            return
        }
        if (probe.kind == ZipImportProbe.Kind.MC_WORLD) {
            workshopArchivePick = file to System.currentTimeMillis()
            openWindow(Win2Kind.WORKSHOP)
            return
        }
        val receipts = mutableListOf<String>()
        var failures = 0
        probe.note?.let {
            failures += 1
            receipts += "注意：$it，未探到的条目没有导入"
        }
        var firstTrack: CoreTrack? = null
        var lastFont: SoundFontEntry? = null

        val midiEntries = probe.midiEntries.distinct()
        if (midiEntries.size != probe.midiEntries.size) {
            receipts += "压缩包里有重名 MIDI 条目，只按第一条导入"
        }
        if (midiEntries.isNotEmpty()) {
            withContext(Dispatchers.IO) {
                library.prepareBatchImport()
            }
            try {
                for (entryName in midiEntries) {
                    try {
                        val result = withContext(Dispatchers.IO) {
                            val bytes = readZipEntryLimited(
                                file, entryName,
                                CoreMidi.MAX_INPUT_BYTES.toLong(),
                                "MIDI 条目超过 64MB 上限",
                            )
                            library.importBytesWithResult(
                                bytes,
                                entryName.substringAfterLast('/')
                                    .substringAfterLast('\\'),
                                deferReload = true,
                            )
                        }
                        if (firstTrack == null) {
                            firstTrack = result.track
                        }
                        receipts += if (result.duplicate) {
                            "MIDI 已存在跳过：$entryName"
                        } else {
                            "MIDI 已导入：$entryName"
                        }
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        failures += 1
                        receipts += "MIDI 失败：$entryName" +
                            "（${e.message ?: "未知错误"}）"
                    }
                }
            } finally {
                withContext(NonCancellable + Dispatchers.IO) {
                    library.reload()
                }
            }
        }

        val fontEntries = probe.soundFontEntries.distinct()
        if (fontEntries.size != probe.soundFontEntries.size) {
            receipts += "压缩包里有重名音色条目，只按第一条导入"
        }
        for (entryName in fontEntries) {
            try {
                val entry = withContext(Dispatchers.IO) {
                    val temp = extractZipEntryToCache(
                        context.cacheDir, file, entryName,
                    )
                    try {
                        soundFontStore.importFromFile(temp)
                    } finally {
                        temp.delete()
                    }
                }
                lastFont = entry
                receipts += "音色库已导入：$entryName" +
                    "（${entry.name}）"
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                failures += 1
                receipts += "音色库失败：$entryName" +
                    "（${e.message ?: "未知错误"}）"
            }
        }
        lastFont?.let { CorePlayer.selectSoundFont(it) }

        val syncEntries = probe.syncPackageEntries.distinct()
        if (syncEntries.size != probe.syncPackageEntries.size) {
            receipts += "压缩包里有重名同步包条目，只按第一条导入"
        }
        for (entryName in syncEntries) {
            try {
                val text = withContext(Dispatchers.IO) {
                    val bytes = readZipEntryLimited(
                        file, entryName,
                        LibrarySyncProtocol.MAX_PACKAGE_BYTES
                            .toLong(),
                        "同步包超过 2 MB 上限，已拒绝导入。",
                    )
                    decodeUtf8Strict(bytes, "同步包")
                }
                val status = importSyncText(text)
                if (status.contains("失败")) {
                    failures += 1
                    receipts += "同步包失败：$entryName（$status）"
                } else {
                    receipts += "同步包已合并：$entryName（$status）"
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                failures += 1
                receipts += "同步包失败：$entryName" +
                    "（${e.message ?: "未知错误"}）"
            }
        }

        if (probe.isMcWorld) {
            workshopArchivePick = file to System.currentTimeMillis()
            receipts += "MC 存档：已送工坊，请在工坊确认导入"
        } else {
            file.delete()
        }
        firstTrack?.let { playTrack(it) }
        if (probe.isMcWorld) openWindow(Win2Kind.WORKSHOP)
        if (failures > 0 ||
            probe.kind == ZipImportProbe.Kind.MIXED
        ) {
            val shown = receipts.take(50)
            errorMessage = "「$displayName」导入结果：" +
                "成功 ${receipts.size - failures} 项、" +
                "失败/未导 $failures 项\n" +
                shown.joinToString("\n") +
                if (receipts.size > shown.size) {
                    "\n…还有 ${receipts.size - shown.size} 项未列出"
                } else {
                    ""
                }
        } else if (receipts.size == 1) {
            toast.show(title = receipts[0])
        } else {
            toast.show(title =
                "「$displayName」导入完成，共 ${receipts.size} 项",
            )
        }
    }

    // 外部 Intent 入口：先置 pending 弹确认框，确认前
    // 不读文件、不导入。文件名先用 uri 末段占位，
    // display name 异步查到再补上（仍是同一 pending
    // 才更新，新 Intent 顶掉旧 pending 时不串名）。
    fun importExternalUri(uri: Uri) {
        val fallbackName = uri.lastPathSegment
            ?.substringAfterLast('/')
            ?.takeIf { it.isNotBlank() }
            ?: "未命名文件"
        pendingExternalImport = uri to fallbackName
        scope.launch {
            val display = withContext(Dispatchers.IO) {
                var name: String? = null
                runCatching {
                    context.contentResolver.query(
                        uri,
                        arrayOf(OpenableColumns.DISPLAY_NAME),
                        null, null, null,
                    )?.use { cursor ->
                        if (cursor.moveToFirst()) {
                            val i = cursor.getColumnIndex(
                                OpenableColumns.DISPLAY_NAME,
                            )
                            if (i >= 0) name = cursor.getString(i)
                        }
                    }
                }
                name?.takeIf { it.isNotBlank() }
            }
            if (display != null &&
                pendingExternalImport?.first == uri
            ) {
                pendingExternalImport = uri to display
            }
        }
    }

    // 外部 App 分享/打开分发（与 iOS 同口径）：MIDI/kar/rmi
    // 及无扩展名靠解析验证导入播放，SF2/SF3/DLS 导入并启用，
    // JSON 同步包合并，zip/mcworld/mcpack 先探包按内容
    // 分发（见 importZipArchive）；成败都明说。
    // 只在用户确认外部导入后调用（见 importExternalUri）。
    fun performExternalImport(uri: Uri) {
        scope.launch {
            try {
                val (name, mime) = withContext(Dispatchers.IO) {
                    var display: String? = null
                    runCatching {
                        context.contentResolver.query(
                            uri,
                            arrayOf(OpenableColumns.DISPLAY_NAME),
                            null, null, null,
                        )?.use { cursor ->
                            if (cursor.moveToFirst()) {
                                val i = cursor.getColumnIndex(
                                    OpenableColumns.DISPLAY_NAME,
                                )
                                if (i >= 0) display = cursor.getString(i)
                            }
                        }
                    }
                    (display ?: uri.lastPathSegment ?: "未命名") to
                        (context.contentResolver.getType(uri) ?: "")
                }
                val ext = name.substringAfterLast('.', "")
                    .lowercase()
                when {
                    ext in listOf("zip", "mcworld", "mcpack") -> {
                        val file = withContext(Dispatchers.IO) {
                            val input = context.contentResolver
                                .openInputStream(uri)
                                ?: throw java.io.IOException(
                                    "读不到这个存档压缩包",
                                )
                            val dir = File(
                                context.cacheDir, "shared-archives",
                            ).apply { mkdirs() }
                            val safeName = name
                                .substringAfterLast('/')
                                .substringAfterLast('\\')
                                .ifBlank { "存档.zip" }
                            val target = File(
                                dir,
                                System.currentTimeMillis()
                                    .toString() + "-" + safeName,
                            )
                            input.use { src ->
                                target.outputStream().use { out ->
                                    val buffer = ByteArray(64 * 1024)
                                    var total = 0L
                                    while (true) {
                                        val read = src.read(buffer)
                                        if (read < 0) break
                                        total += read
                                        require(
                                            total <=
                                                2L * 1024 * 1024 * 1024,
                                        ) {
                                            "存档压缩包超过 2 GB，" +
                                                "已拒绝导入。"
                                        }
                                        out.write(buffer, 0, read)
                                    }
                                }
                            }
                            target
                        }
                        importZipArchive(file, name)
                    }
                    ext in listOf("sf2", "sf3", "dls") -> {
                        // 走音色库自带 importFromUri：大小申报
                        // 校验+硬顶+校验落盘，不无上限拷 cache
                        val entry = withContext(Dispatchers.IO) {
                            soundFontStore.importFromUri(uri)
                        }
                        CorePlayer.selectSoundFont(entry)
                        toast.show(title =
                            "音色库「${entry.name}」已导入，正在启用",
                        )
                    }
                    ext == "json" || mime == "application/json" -> {
                        // 流式限读 2MB：超限边读边拒，不先全量
                        // 落盘再查（大文件填满存储）
                        val text = withContext(Dispatchers.IO) {
                            val input = context.contentResolver
                                .openInputStream(uri)
                                ?: throw java.io.IOException(
                                    "读不到这个同步包文件",
                                )
                            val bytes = input.use { src ->
                                val out = java.io.ByteArrayOutputStream()
                                val buffer = ByteArray(32 * 1024)
                                var total = 0
                                while (true) {
                                    val read = src.read(buffer)
                                    if (read < 0) break
                                    total += read
                                    require(total <= 2 * 1024 * 1024) {
                                        "同步包超过 2 MB 上限，已拒绝导入。"
                                    }
                                    out.write(buffer, 0, read)
                                }
                                out.toByteArray()
                            }
                            try {
                                Charsets.UTF_8.newDecoder()
                                    .onMalformedInput(
                                        java.nio.charset.CodingErrorAction
                                            .REPORT,
                                    )
                                    .onUnmappableCharacter(
                                        java.nio.charset.CodingErrorAction
                                            .REPORT,
                                    )
                                    .decode(
                                        java.nio.ByteBuffer.wrap(bytes),
                                    )
                                    .toString()
                            } catch (_: Exception) {
                                throw java.io.IOException(
                                    "同步包不是有效的 UTF-8 文本。",
                                )
                            }
                        }
                        importSyncText(text)
                    }
                    else -> importMidiUri(uri)
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                errorMessage = "导入失败：${e.message ?: "未知错误"}"
            }
        }
    }


    fun shareFile(file: File, name: String) {
        scope.launch {
            try {
                val uri = FileProvider.getUriForFile(
                    context, "ci.kz.kotiya.midiplayer.fileprovider", file,
                )
                val intent = Intent(Intent.ACTION_SEND).apply {
                    type = "*/*"
                    putExtra(Intent.EXTRA_STREAM, uri)
                    putExtra(Intent.EXTRA_TITLE, name)
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                }
                context.startActivity(Intent.createChooser(intent, "分享 $name"))
            } catch (e: Exception) {
                errorMessage = "分享失败：${e.message ?: "未知错误"}"
            }
        }
    }

    fun applyFullscreen() {
        val act = activity ?: return
        val controller = WindowCompat.getInsetsController(
            act.window, act.window.decorView,
        )
        // 刘海区短边延伸：全屏时内容不因挖孔留黑边/跳变
        if (Build.VERSION.SDK_INT >= 28) {
            act.window.attributes =
                act.window.attributes.apply {
                    layoutInDisplayCutoutMode = android.view
                        .WindowManager.LayoutParams
                        .LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
                }
        }
        if (fullscreen) {
            // 固定瞬时栏行为：滑动短暂露出后自动隐，
            // 布局 insets 由根 Box 侧固定（见下），
            // 露出期间桌面不被顶起浮动。
            controller.systemBarsBehavior =
                WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            controller.hide(WindowInsetsCompat.Type.systemBars())
        } else {
            controller.systemBarsBehavior =
                WindowInsetsControllerCompat.BEHAVIOR_DEFAULT
            controller.show(WindowInsetsCompat.Type.systemBars())
        }
    }

    LaunchedEffect(fullscreen) { applyFullscreen() }
    // 从文件选择器/后台回来系统栏常被系统恢复显示：
    // ON_RESUME 重申全屏，不等用户再切一次开关。
    DisposableEffect(activity, fullscreen) {
        val lifecycle = activity?.let {
            (it as? ComponentActivity)?.lifecycle
        }
        if (lifecycle == null) {
            onDispose { }
        } else {
            val observer = LifecycleEventObserver { _, event ->
                if (event == Lifecycle.Event.ON_RESUME) {
                    applyFullscreen()
                }
            }
            lifecycle.addObserver(observer)
            onDispose { lifecycle.removeObserver(observer) }
        }
    }
    // 曲库刷新/导入只保序同步队列，不重置用户队列与当前曲。
    LaunchedEffect(tracks) {
        CorePlayer.refreshQueueFromLibrary(tracks)
    }
    LaunchedEffect(Unit) {
        registerExternalUriHandler { uri -> importExternalUri(uri) }
        if (initialExternalUri != null) importExternalUri(initialExternalUri)
    }
    LaunchedEffect(state.errorMessage) {
        val message = state.errorMessage
        if (message != null) {
            errorMessage = message
            CorePlayer.clearError()
        }
    }

    // 封面状态真接：当前曲或曲库首曲，palette 环境光随曲
    val coverTrack = state.currentTrack ?: tracks.firstOrNull()
    val coverPalette = remember(coverTrack?.id, state.parsed) {
        val parsed = state.parsed
        if (coverTrack != null && parsed != null &&
            state.currentTrack?.id == coverTrack.id
        ) {
            val sig = CoreCoverEngine.signature(coverTrack.id, parsed)
            CoreCoverEngine.selectPalette(
                sig.bpm, sig.noteDensity, sig.trackCount,
                CoreCoverEngine.hashOf(sig.fingerprint),
            )
        } else if (coverTrack != null) {
            val density = if (coverTrack.duration > 0) {
                coverTrack.noteCount / coverTrack.duration
            } else {
                0.0
            }
            CoreCoverEngine.selectPalette(
                120.0, density, coverTrack.channelCount,
                CoreCoverEngine.hashOf(coverTrack.id),
            )
        } else {
            CoreCoverEngine.fallback
        }
    }
    // position 下沉：只持 State 不在组合期读值，进度经
    // derivedStateOf 给 Dock/小部件读，逐帧 position 不再
    // 重组整屏（工坊窗不再被播放进度拖着整屏重组）
    val positionState = CorePlayer.positionFlow.collectAsState()
    val coverProgressState = remember(state.duration) {
        derivedStateOf {
            if (state.duration > 0) {
                (positionState.value / state.duration)
                    .toFloat().coerceIn(0f, 1f)
            } else {
                0f
            }
        }
    }
    // songs/currentSong remember 缓存：tracks 不变时列表
    // 引用稳定，工坊面板不因父级重组整屏重建 Song 列表
    val workshopSongs = remember(tracks) {
        tracks.map { it.toSong() }
    }
    val currentSong = remember(state.currentTrack) {
        state.currentTrack?.toSong()
    }
    val cover = ShellCoverState(
        title = coverTrack?.let {
            displayTitles[it.id] ?: library.displayTitle(it)
        } ?: "MC音乐工坊",
        accent = coverPalette.accentColor,
        isPlaying = state.isPlaying,
        isPreparing = state.currentTrack != null &&
            (state.isPreparing || state.soundFontLoading),
        progress = 0f,
        progressState = coverProgressState,
    )

    // 编辑器解析（当前曲或首曲，后台解析）。双解析降级：
    // core2 已知音符数（当前曲用播放解析结果，未播的首曲
    // 用曲库扫描音符数）超阈值先明示降级、不打开编辑，
    // 不让旧解析器再建第二份全量对象图；未超才解析且
    // 带 noteLimit 中途把关（乐谱入口同口径，见 Ui2Panels）。
    val editorTrack = state.currentTrack ?: tracks.firstOrNull()
    val editorKnownNotes = if (
        state.currentTrack?.id != null &&
        state.currentTrack?.id == editorTrack?.id
    ) {
        state.parsed?.notes?.size ?: editorTrack?.noteCount ?: 0
    } else {
        editorTrack?.noteCount ?: 0
    }
    val editorState by produceState<Pair<ParsedMidi?, String?>>(
        initialValue = null to null,
        editorTrack?.id, editorKnownNotes,
    ) {
        value = null to null
        val track = editorTrack ?: return@produceState
        val degrade = ParsedMidi.legacyDegradeReason(
            editorKnownNotes,
        )
        if (degrade != null) {
            value = null to degrade
            return@produceState
        }
        value = withContext<Pair<ParsedMidi?, String?>>(
            Dispatchers.IO,
        ) {
            runCatching {
                ParsedMidi.parse(
                    track.file.readBytes(),
                    noteLimit =
                        ParsedMidi.LEGACY_DUAL_PARSE_NOTE_LIMIT,
                )
            }.fold(
                onSuccess = { it to null },
                onFailure = {
                    null to "编辑器解析失败：" +
                        (it.message ?: "未知错误")
                },
            )
        }
    }
    val editorParsed = editorState.first
    val editorDegrade = editorState.second

    // 无 Material Scaffold：Box + MochiToastHost 浮层。
    // 全屏只避键盘与挖孔（系统栏瞬时露出不顶桌面）；
    // 非全屏再并系统栏。edge-to-edge 下 adjustResize
    // 不替代 IME insets，旧口径键盘会盖 Dock/聚焦框，
    // 横屏挖孔会压面板左端。
    Box(
        Modifier.fillMaxSize().background(Win.DisplayBg)
            .windowInsetsPadding(
                if (fullscreen) {
                    WindowInsets.ime.union(
                        WindowInsets.displayCutout,
                    )
                } else {
                    WindowInsets.systemBarsIgnoringVisibility
                        .union(WindowInsets.ime)
                        .union(WindowInsets.displayCutout)
                },
            ),
    ) {
        Box(Modifier.fillMaxSize()) {
            ShellRoot(
                glowColor = coverPalette.glowColor,
                cover = cover,
                importActions = ShellImportActions(
                    onImportMidi = { pickerMode = PickerMode.MIDI },
                    onImportSoundFont = { pickerMode = PickerMode.SOUNDFONT },
                    onImportSyncPackage = { pickerMode = PickerMode.SYNC_IMPORT },
                ),
                onCoverClick = { openWindow(Win2Kind.TRANSPORT) },
                onManagerReady = { shellManager = it },
                content = mapOf(
                    Win2Kind.LIBRARY to {
                        // 歌单·工具进曲库头行排队，不再悬浮压导入按钮
                        Ui2LibraryPanel(
                            library = library,
                            onImportMidi = {
                                pickerMode = PickerMode.MIDI
                            },
                            onOpenWindow = { openWindow(it) },
                            headerActions = {
                                Ui2FeaturesEntryButton(
                                    library = library,
                                    onExportFile = { file, name ->
                                        requestSave(file, name, "批量导出")
                                    },
                                )
                            },
                        )
                    },
                    Win2Kind.WORKSHOP to {
                        Ui2WorkshopPanel(
                            currentSong = currentSong,
                            songs = workshopSongs,
                            mutedChannels = state.mutedChannels,
                            soloChannels = state.soloChannels,
                            channelUserVolumes = state.channelUserVolumes,
                            transpose = state.transpose,
                            savePick = workshopSavePick,
                            onPickSave = {
                                pickerForArchive = false
                                pickerMode = PickerMode.WORKSHOP_SAVE
                            },
                            archivePick = workshopArchivePick,
                            onPickArchive = {
                                pickerForArchive = true
                                pickerMode = PickerMode.WORKSHOP_SAVE
                            },
                            onExport = {
                                file, name, detail,
                                recordKey, onResult ->
                                requestSave(
                                    file, name, "MC 工坊",
                                    detail, recordKey, onResult,
                                )
                            },
                        )
                    },
                    Win2Kind.SEARCH to {
                        Ui2SearchPanel(
                            library = library,
                            onImportMidi = { pickerMode = PickerMode.MIDI },
                            onImportSoundFont = {
                                pickerMode = PickerMode.SOUNDFONT
                            },
                            onOpenWindow = { openWindow(it) },
                        )
                    },
                    Win2Kind.CONTROL to {
                        Ui2ControlPanel(
                            library = library,
                            onOpenWindow = { openWindow(it) },
                        )
                    },
                    Win2Kind.TRANSPORT to {
                        Ui2TransportPanel(onGoLibrary = {
                            openWindow(Win2Kind.LIBRARY)
                        })
                    },
                    Win2Kind.PROJECT to {
                        Ui2TracksPanel(onGoLibrary = {
                            openWindow(Win2Kind.LIBRARY)
                        })
                    },
                    Win2Kind.ROLL to {
                        Ui2RollPanel(onGoLibrary = {
                            openWindow(Win2Kind.LIBRARY)
                        })
                    },
                    Win2Kind.MIXER to {
                        Ui2MixerPanel(onGoLibrary = {
                            openWindow(Win2Kind.LIBRARY)
                        })
                    },
                    Win2Kind.SCORE to {
                        Ui2ScorePanel(
                            onGoLibrary = { openWindow(Win2Kind.LIBRARY) },
                            onExportPng = { file, name ->
                                requestSave(file, name, "乐谱 PNG")
                            },
                        )
                    },
                    Win2Kind.EDITOR to {
                        Ui2EditorPanel(
                            parsed = editorParsed,
                            degradeReason = editorDegrade,
                            title = editorTrack?.let {
                                displayTitles[it.id] ?:
                                    library.displayTitle(it)
                            } ?: "MIDI 编辑器",
                            onExportWithResult = { data, name, done ->
                                scope.launch {
                                    try {
                                        val result = withContext(Dispatchers.IO) {
                                            library.importBytesWithResult(data, name)
                                        }
                                        done(true)
                                        toast.show(title =
                                            if (result.duplicate) {
                                                "内容已在曲库，未重复导出「" +
                                                    library.displayTitle(
                                                        result.track,
                                                    ) + "」"
                                            } else {
                                                "已导出到曲库「" +
                                                    library.displayTitle(
                                                        result.track,
                                                    ) + "」"
                                            },
                                        )
                                    } catch (e: CancellationException) {
                                        throw e
                                    } catch (e: Exception) {
                                        done(false)
                                        errorMessage =
                                            "编辑器导出失败：${e.message ?: "未知错误"}"
                                    }
                                }
                            },
                            onClose = { shellManager?.close(Win2Kind.EDITOR) },
                            onGoLibrary = { openWindow(Win2Kind.LIBRARY) },
                        )
                    },
                    Win2Kind.SOUND to {
                        Ui2SoundPanel(onImportSoundFont = {
                            pickerMode = PickerMode.SOUNDFONT
                        })
                    },
                    Win2Kind.SETTINGS to {
                        Ui2SettingsPanel(
                            state = state,
                            themeMode = themeMode,
                            onThemeModeChange = onThemeModeChange,
                            followPlayhead = followPlayhead,
                            fullscreen = fullscreen,
                            onToggleFollow = { followPlayhead = !followPlayhead },
                            onToggleFullscreen = { fullscreen = !fullscreen },
                            onResetLayout = {
                                shellManager?.resetLayout(
                                    configuration.screenWidthDp >=
                                        configuration.screenHeightDp,
                                )
                            },
                            songs = tracks,
                            library = library,
                            soundFonts = soundFonts,
                            onOpenWindow = { openWindow(it) },
                            onCloseWindow = { shellManager?.close(it) },
                            syncStatus = syncStatus,
                            onExportSync = { exportSync() },
                            onImportSync = {
                                pickerMode = PickerMode.SYNC_IMPORT
                            },
                            onShareFile = { file, name -> shareFile(file, name) },
                            onReplayOnboarding = {
                                showOnboarding = true
                            },
                        )
                    },
                    Win2Kind.ABOUT to { Ui2AboutPanel() },
                    Win2Kind.LICENSE to { Ui2LicensePanel() },
                    Win2Kind.HELP to { Ui2HelpPanel() },
                ),
            )
        }
        // Toast 浮层必须在根 BoxScope 内（align 才合法），
        // 且不能塞进 pickerMode?.let——否则没开选文件时提示永远不显示。
        MochiToastHost(
            state = toast,
            modifier = Modifier.align(Alignment.BottomCenter)
                .padding(bottom = 96.dp),
        )
    }

    pickerMode?.let { mode ->
        WinFilePickerDialog(
            mode = mode,
            onDismiss = {
                pickerMode = null
                pendingSave?.let { request ->
                    request.source.delete()
                    request.onResult(false, "已取消保存")
                }
                pendingSave = null
            },
            suggestedName = pendingSave?.name ?: "",
            saveExtension = pendingSave?.name
                ?.substringAfterLast('.', "")
                ?.takeIf { ext ->
                    ext.isNotEmpty() && ext.all { it.isLetterOrDigit() }
                } ?: "png",
            onPick = { files ->
                pickerMode = null
                when (mode) {
                    PickerMode.MIDI -> importMidiFiles(files)
                    PickerMode.SOUNDFONT ->
                        files.firstOrNull()?.let { importSoundFontFile(it) }
                    PickerMode.WORKSHOP_SAVE ->
                        files.firstOrNull()?.let { file ->
                            if (pickerForArchive) {
                                workshopArchivePick =
                                    file to System.currentTimeMillis()
                            } else {
                                workshopSavePick =
                                    file to System.currentTimeMillis()
                            }
                            openWindow(Win2Kind.WORKSHOP)
                        }
                    PickerMode.SYNC_IMPORT ->
                        files.firstOrNull()?.let { importSyncFile(it) }
                    PickerMode.SAVE -> {
                        val request = pendingSave
                        val target = files.firstOrNull()
                        if (request != null && target != null) {
                            // 先取走：拷贝期间新导出写入的 pending
                            // 不被旧拷贝完成时无条件清掉
                            if (pendingSave === request) {
                                pendingSave = null
                            }
                            scope.launch {
                                try {
                                    withContext(Dispatchers.IO) {
                                        copyFileAtomically(request.source, target)
                                    }
                                    request.source.delete()
                                    ExportHistoryStore.recordOnce(
                                        context, request.recordKey,
                                        request.kind,
                                        target.name,
                                        request.detail,
                                    )
                                    request.onResult(
                                        true, target.name,
                                    )
                                    toast.show(title = "已导出：${target.name}")
                                } catch (e: CancellationException) {
                                    throw e
                                } catch (e: Exception) {
                                    request.onResult(
                                        false,
                                        e.message ?: "未知错误",
                                    )
                                    errorMessage =
                                        "导出失败：${e.message ?: "未知错误"}"
                                }
                            }
                        } else {
                            pendingSave?.let { request ->
                                request.source.delete()
                                request.onResult(
                                    false, "已取消保存",
                                )
                            }
                            pendingSave = null
                        }
                    }
                }
            },
        )
    }

    // 多选导入进度浮卡（27.8.24）
    importProgress?.let { (done, total, name) ->
        Box(
            Modifier.fillMaxSize().padding(bottom = 96.dp),
            contentAlignment = Alignment.BottomCenter,
        ) {
            Text(
                "正在导入 $done/$total" +
                    if (name.isEmpty()) " · 正在刷新曲库…"
                    else " · $name",
                fontSize = 14.sp,
                fontWeight = FontWeight.Medium,
                modifier = Modifier.padding(horizontal = 24.dp),
            )
        }
    }

    // 错误/回执提示：Mochi 玻璃确认框（旧确认框换芯），
    // 长回执原文照显、单动作「知道了」与点外关闭语义不变。
    errorMessage?.let { message ->
        MochiConfirmationDialog(
            visible = true,
            onDismissRequest = { errorMessage = null },
            title = "提示",
            message = message,
            actions = persistentListOf(
                MochiDialogAction(
                    label = "知道了",
                    role = MochiDialogActionRole.Primary,
                    onClick = { errorMessage = null },
                ),

            ),
        )
    }

    // 开屏引导全屏层：首次自动一遍 / 设置手动重播。
    // 完成即落盘标记，二次启动断言不显示。
    // 进出淡入淡出（旧版整屏硬切盖住/露出主界面）；
    // 动画总闸关时瞬时，退出动画可打断重开。
    val onboardingMotion =
        ci.kz.kotiya.midiplayer.ui2.ui2MotionEnabled()
    AnimatedVisibility(
        visible = showOnboarding,
        enter = if (onboardingMotion) {
            fadeIn(tween(280))
        } else {
            EnterTransition.None
        },
        exit = if (onboardingMotion) {
            fadeOut(tween(220))
        } else {
            ExitTransition.None
        },
    ) {
        Ui2Onboarding(onFinish = {
            onboardingPrefs.edit()
                .putBoolean("duet_onboarding_seen_v1", true)
                .apply()
            showOnboarding = false
        })
    }

    // 外部导入确认框：放在开屏引导层之后，冷启动带
    // 外部文件进来时不被引导盖住。确认动作捕获组合期
    // 的 pendingExternal，库先执行 onClick 再回调
    // onDismissRequest 清 pending，顺序不影响导入；
    // 取消/点外关闭只清 pending，不导入。
    val pendingExternal = pendingExternalImport
    MochiConfirmationDialog(
        visible = pendingExternal != null,
        onDismissRequest = { pendingExternalImport = null },
        title = "导入外部文件？",
        message = "「${pendingExternal?.second ?: ""}」" +
            "来自其他应用。确认后按文件类型处理：" +
            "MIDI 导入曲库并播放；音色库（SF2/SF3/DLS）" +
            "导入并启用；同步包合并，可能覆盖收藏与" +
            "播放列表；存档/压缩包送工坊处理。" +
            "取消则不导入。",
        actions = persistentListOf(
            MochiDialogAction(
                label = "确认导入",
                role = MochiDialogActionRole.Primary,
                onClick = {
                    pendingExternal?.let { (uri, _) ->
                        performExternalImport(uri)
                    }
                },
            ),
            MochiDialogAction(
                label = "取消",
                role = MochiDialogActionRole.Cancel,
            ),
        ),
    )
}
