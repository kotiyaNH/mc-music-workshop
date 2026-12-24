package ci.kz.kotiya.midiplayer

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.OpenableColumns
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.SystemBarStyle
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import ci.kz.kotiya.midiplayer.core2.CoreCoverEngine
import ci.kz.kotiya.midiplayer.core2.CoreLibrary
import ci.kz.kotiya.midiplayer.core2.CorePlayer
import ci.kz.kotiya.midiplayer.core2.CoreTrack
import ci.kz.kotiya.midiplayer.ui2.Ui2AboutPanel
import ci.kz.kotiya.midiplayer.ui2.Ui2ControlPanel
import ci.kz.kotiya.midiplayer.ui2.Ui2EditorPanel
import ci.kz.kotiya.midiplayer.ui2.Ui2FeaturesEntryButton
import ci.kz.kotiya.midiplayer.ui2.Ui2HelpPanel
import ci.kz.kotiya.midiplayer.ui2.Ui2LibraryPanel
import ci.kz.kotiya.midiplayer.ui2.Ui2LicensePanel
import ci.kz.kotiya.midiplayer.ui2.Ui2MixerPanel
import ci.kz.kotiya.midiplayer.ui2.Ui2RollPanel
import ci.kz.kotiya.midiplayer.ui2.Ui2ScorePanel
import ci.kz.kotiya.midiplayer.ui2.Ui2SearchPanel
import ci.kz.kotiya.midiplayer.ui2.Ui2SettingsPanel
import ci.kz.kotiya.midiplayer.ui2.Ui2SoundPanel
import ci.kz.kotiya.midiplayer.ui2.Ui2TracksPanel
import ci.kz.kotiya.midiplayer.ui2.Ui2TransportPanel
import ci.kz.kotiya.midiplayer.ui2.Ui2WorkshopPanel
import ci.kz.kotiya.midiplayer.ui2.shell.ShellCoverState
import ci.kz.kotiya.midiplayer.ui2.shell.ShellImportActions
import ci.kz.kotiya.midiplayer.ui2.shell.ShellRoot
import ci.kz.kotiya.midiplayer.ui2.shell.Win2Kind
import ci.kz.kotiya.midiplayer.ui2.shell.Win2Manager
import ci.kz.kotiya.midiplayer.ui2.Ui2WallpaperStore
import java.io.File
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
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
        super.onCreate(savedInstanceState)
        enableEdgeToEdge(
            statusBarStyle = SystemBarStyle.dark(android.graphics.Color.TRANSPARENT),
            navigationBarStyle = SystemBarStyle.dark(android.graphics.Color.TRANSPARENT),
        )
        DesktopStore.init(applicationContext)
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
    val context = LocalContext.current
    val dark = when (themeMode) {
        ThemeMode.SYSTEM -> isSystemInDarkTheme()
        ThemeMode.LIGHT -> false
        ThemeMode.DARK -> true
    }
    Win.palette = if (dark) WinDarkPalette else WinLightPalette
    SideEffect {
        val activity = context as? Activity ?: return@SideEffect
        val controller = WindowCompat.getInsetsController(
            activity.window, activity.window.decorView,
        )
        controller.isAppearanceLightStatusBars = !dark
        controller.isAppearanceLightNavigationBars = !dark
    }
    val scheme = if (dark) {
        darkColorScheme(
            primary = Color(0xFFF2F2F2), onPrimary = Color(0xFF0A0A0A),
            background = Color(0xFF0A0A0A), onBackground = Color(0xFFF2F2F2),
            surface = Color(0xFF1A1A1A).copy(alpha = 0.92f),
            onSurface = Color(0xFFF2F2F2),
        )
    } else {
        lightColorScheme(
            primary = Color(0xFF0A0A0A), onPrimary = Color(0xFFF2F2F2),
            background = Color(0xFFF2F4F8), onBackground = Color(0xFF0A0A0A),
            surface = Color.White.copy(alpha = 0.92f),
            onSurface = Color(0xFF0A0A0A),
        )
    }
    MaterialTheme(colorScheme = scheme, content = content)
}

/** 保存选择器待落盘请求：源文件 + 建议名 + 记录类型。 */
private data class PendingSave(val source: File, val name: String, val kind: String)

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

private fun CoreTrack.toSong(): Song =
    Song(id = id, title = title, file = file, duration = duration,
        channelCount = channelCount, noteCount = noteCount)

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
    val snackbar = remember { SnackbarHostState() }
    var errorMessage by remember { mutableStateOf<String?>(null) }
    var syncStatus by remember { mutableStateOf("") }
    var pickerMode by remember { mutableStateOf<PickerMode?>(null) }
    var pendingSave by remember { mutableStateOf<PendingSave?>(null) }
    var workshopSavePick by remember { mutableStateOf<Pair<File, Long>?>(null) }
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
        if (state.currentTrack?.id != track.id) {
            CorePlayer.setQueue(tracks)
            library.recordPlayed(track.id)
            CorePlayer.load(
                track, autoplay = true,
                startAt = library.resumePosition(track.id, track.duration),
            )
        } else {
            CorePlayer.togglePlay()
        }
    }

    fun importMidiUri(uri: Uri) {
        scope.launch {
            try {
                val result = withContext(Dispatchers.IO) {
                    library.importFromUriWithResult(uri)
                }
                playTrack(result.track)
                snackbar.showSnackbar(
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
            for (file in files) {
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
            withContext(Dispatchers.IO) { library.reload() }
            if (first != null) playTrack(first)
            val failed = files.size - imported - duplicates
            if (failed == 0 && duplicates == 0) {
                snackbar.showSnackbar("已导入 $imported 首 MIDI")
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
                snackbar.showSnackbar("音色库「${entry.name}」已导入，正在启用")
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                errorMessage = "音色库导入失败：${e.message ?: "未知错误"}"
            }
        }
    }

    fun requestSave(source: File, name: String, kind: String) {
        pendingSave?.source?.delete()
        pendingSave = PendingSave(source, sanitizeExportName(name, "导出文件"), kind)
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

    suspend fun importSyncText(text: String) {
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
                snackbar.showSnackbar("曲库同步包已导入合并")
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                syncStatus = "同步包导入失败：${e.message ?: "未知错误"}"
                errorMessage = syncStatus
            }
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

    // 外部 App 分享/打开分发（与 iOS 同口径）：MIDI/kar/rmi
    // 及无扩展名靠解析验证导入播放，SF2/SF3/DLS 导入并启用，
    // JSON 同步包合并；成败都明说，不再只认 MIDI 静默失败。
    fun importExternalUri(uri: Uri) {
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
                    ext in listOf("sf2", "sf3", "dls") -> {
                        // 走音色库自带 importFromUri：大小申报
                        // 校验+硬顶+校验落盘，不无上限拷 cache
                        val entry = withContext(Dispatchers.IO) {
                            soundFontStore.importFromUri(uri)
                        }
                        CorePlayer.selectSoundFont(entry)
                        snackbar.showSnackbar(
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
        if (fullscreen) {
            controller.systemBarsBehavior =
                WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            controller.hide(WindowInsetsCompat.Type.systemBars())
        } else {
            controller.show(WindowInsetsCompat.Type.systemBars())
        }
    }

    LaunchedEffect(fullscreen) { applyFullscreen() }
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
    val position by CorePlayer.positionFlow.collectAsState()
    val cover = ShellCoverState(
        title = coverTrack?.let {
            displayTitles[it.id] ?: library.displayTitle(it)
        } ?: "MC音乐工坊",
        accent = coverPalette.accentColor,
        isPlaying = state.isPlaying,
        progress = if (state.duration > 0) {
            (position / state.duration).toFloat().coerceIn(0f, 1f)
        } else {
            0f
        },
    )

    // 编辑器解析（当前曲或首曲，后台解析）
    val editorTrack = state.currentTrack ?: tracks.firstOrNull()
    val editorParsed by produceState<ParsedMidi?>(
        initialValue = null, editorTrack?.id,
    ) {
        value = null
        val track = editorTrack ?: return@produceState
        value = withContext(Dispatchers.IO) {
            runCatching { ParsedMidi.parse(track.file.readBytes()) }.getOrNull()
        }
    }

    Scaffold(
        snackbarHost = { SnackbarHost(snackbar) },
    ) { padding ->
        Box(Modifier.fillMaxSize().padding(padding)) {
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
                            currentSong = state.currentTrack?.toSong(),
                            songs = tracks.map { it.toSong() },
                            mutedChannels = state.mutedChannels,
                            soloChannels = state.soloChannels,
                            channelUserVolumes = state.channelUserVolumes,
                            transpose = state.transpose,
                            savePick = workshopSavePick,
                            onPickSave = { pickerMode = PickerMode.WORKSHOP_SAVE },
                            onExport = { file, name ->
                                requestSave(file, name, "MC 工坊")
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
                                        snackbar.showSnackbar(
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
                        )
                    },
                    Win2Kind.ABOUT to { Ui2AboutPanel() },
                    Win2Kind.LICENSE to { Ui2LicensePanel() },
                    Win2Kind.HELP to { Ui2HelpPanel() },
                ),
            )
        }
    }

    pickerMode?.let { mode ->
        WinFilePickerDialog(
            mode = mode,
            onDismiss = {
                pickerMode = null
                pendingSave?.source?.delete()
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
                            workshopSavePick = file to System.currentTimeMillis()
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
                                    ExportHistoryStore.record(
                                        context, request.kind, target.name,
                                    )
                                    snackbar.showSnackbar("已导出：${target.name}")
                                } catch (e: CancellationException) {
                                    throw e
                                } catch (e: Exception) {
                                    errorMessage =
                                        "导出失败：${e.message ?: "未知错误"}"
                                }
                            }
                        } else {
                            pendingSave?.source?.delete()
                            pendingSave = null
                        }
                    }
                }
            },
        )
    }

    errorMessage?.let { message ->
        AlertDialog(
            onDismissRequest = { errorMessage = null },
            title = { Text("提示") },
            text = { Text(message) },
            confirmButton = {
                TextButton(onClick = { errorMessage = null }) { Text("知道了") }
            },
        )
    }
}
