package ci.kz.kotiya.midiplayer.ui2

import android.graphics.Bitmap
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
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
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import ci.kz.kotiya.midiplayer.Ui2AccentStore
import ci.kz.kotiya.midiplayer.Win
import ci.kz.kotiya.midiplayer.core2.CoreCoverEngine
import ci.kz.kotiya.midiplayer.core2.CoreCoverKind
import ci.kz.kotiya.midiplayer.core2.CoreCoverOverride
import ci.kz.kotiya.midiplayer.core2.CoreCoverStore
import ci.kz.kotiya.midiplayer.ui2.shell.ShellTokens
import ui.feice.mochi.basic.MochiBadge
import ui.feice.mochi.basic.MochiSelectFrame
import ui.feice.mochi.basic.MochiSelectionCheck
import ui.feice.mochi.basic.MochiSurface
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * 更换封面：12 张预制图可视化网格 + 相册/文件选图
 * （方形裁切预览后确认）+ 恢复默认。单曲/歌单/专辑
 * 共用，作用域键由调用方给（见 CoreCoverStore）。
 * 预制素材未进包时网格显示莫奈色占位并明说，选中
 * 仍落盘，素材进包后自动显示真图。
 */
@Composable
internal fun Ui2CoverPickerDialog(
    title: String,
    scopeKey: String,
    onDismiss: () -> Unit,
    onStatus: (String) -> Unit = {},
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    LaunchedEffect(Unit) { CoreCoverStore.ensureLoaded(context) }
    val overrides by CoreCoverStore.overrides.collectAsState()
    val current = overrides[scopeKey]
    var pendingUri by remember { mutableStateOf<Uri?>(null) }
    var preview by remember { mutableStateOf<Bitmap?>(null) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }

    val photoPicker = rememberLauncherForActivityResult(
        ActivityResultContracts.PickVisualMedia(),
    ) { uri -> if (uri != null) pendingUri = uri }
    val getContent = rememberLauncherForActivityResult(
        ActivityResultContracts.GetContent(),
    ) { uri -> if (uri != null) pendingUri = uri }

    LaunchedEffect(pendingUri) {
        val uri = pendingUri ?: run {
            preview = null
            return@LaunchedEffect
        }
        preview = withContext(Dispatchers.IO) {
            CoreCoverStore.decodePreview(context, uri)
        }
        if (preview == null) {
            error = "所选图片读不出来，换一张试试"
            pendingUri = null
        }
    }

    Dialog(onDismissRequest = onDismiss) {
        // 内层卡：MochiSurface 换芯（原自绘 clip+background+
        // border）；内边距与滚动原样。
        MochiSurface(
            modifier = Modifier.fillMaxWidth()
                .heightIn(max = 640.dp),
            shape = Ui2CardShape,
            color = Ui2.CardFill,
            contentColor = Win.TextMain,
        ) {
        Column(
            Modifier.fillMaxWidth()
                .padding(20.dp)
                .verticalScroll(rememberScrollState()),
        ) {
            Text(
                "更换封面", color = Win.TextMain, fontSize = 18.sp,
                fontWeight = FontWeight.ExtraBold,
            )
            Text(
                title, color = Win.TextDim, fontSize = 13.sp,
                maxLines = 1, overflow = TextOverflow.Ellipsis,
            )
            Spacer(Modifier.height(6.dp))
            Text(
                "预制图与自定义图只存本机：不随曲库同步、" +
                    "不进导出包；重启不丢，恢复默认即清除。",
                color = Win.TextDim, fontSize = 11.sp,
            )
            error?.let {
                Spacer(Modifier.height(6.dp))
                Text(it, color = Win.Danger, fontSize = 12.sp)
            }
            Spacer(Modifier.height(12.dp))
            // 预制图网格 4 列 × 3 行
            for (row in CoreCoverStore.PRESET_IDS.chunked(4)) {
                Row(
                    Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    for (presetId in row) {
                        val selected = current?.kind ==
                            CoreCoverKind.PRESET &&
                            current.ref == presetId
                        // 预制格：MochiSelectFrame（选中同心描边+
                        // 回弹、单选语义）+ SelectionCheck 勾 +
                        // MochiBadge「已选」；库无 enabled，busy
                        // 时吞点击（原 clickable enabled 同义）。
                        MochiSelectFrame(
                            selected = selected,
                            onClick = {
                                if (!busy) {
                                    CoreCoverStore.setPreset(
                                        context, scopeKey, presetId,
                                    )
                                    onStatus("封面已更换为预制图")
                                    onDismiss()
                                }
                            },
                            modifier = Modifier.weight(1f)
                                .aspectRatio(1f),
                            cornerRadius = ShellTokens.CornerSmall,
                        ) {
                            Box(
                                Modifier.fillMaxWidth()
                                    .aspectRatio(1f),
                                contentAlignment = Alignment.Center,
                            ) {
                                PresetThumb(
                                    presetId, Modifier.fillMaxWidth(),
                                )
                                if (selected) {
                                    MochiSelectionCheck(
                                        true,
                                        Modifier.align(Alignment.TopEnd)
                                            .padding(4.dp),
                                    )
                                    MochiBadge(
                                        text = "已选",
                                        modifier = Modifier
                                            .align(Alignment.BottomCenter)
                                            .padding(bottom = 4.dp),
                                        color = Color.Black
                                            .copy(alpha = 0.55f),
                                        contentColor = Color.White,
                                    )
                                }
                            }
                        }
                    }
                    repeat(4 - row.size) {
                        Spacer(Modifier.weight(1f))
                    }
                }
                Spacer(Modifier.height(8.dp))
            }
            val anyAsset = remember {
                CoreCoverStore.PRESET_IDS.any {
                    CoreCoverStore.presetAssetPresent(context, it)
                }
            }
            if (!anyAsset) {
                Text(
                    "预制素材尚未随包到达，网格暂为色块占位；" +
                        "先选好，素材进包后自动显示真图。",
                    color = Win.TextDim, fontSize = 11.sp,
                )
                Spacer(Modifier.height(8.dp))
            }
            // 自定义选图 + 方形裁切预览
            preview?.let { bitmap ->
                Text(
                    "方形裁切预览（中心裁切）",
                    color = Win.TextMain, fontSize = 13.sp,
                    fontWeight = FontWeight.Bold,
                )
                Spacer(Modifier.height(6.dp))
                Image(
                    bitmap = bitmap.asImageBitmap(),
                    contentDescription = "自定义封面裁切预览",
                    contentScale = ContentScale.Crop,
                    modifier = Modifier.size(160.dp)
                        .clip(Ui2InnerShape)
                        .align(Alignment.CenterHorizontally),
                )
                Spacer(Modifier.height(8.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Ui2PrimaryButton(
                        if (busy) "保存中…" else "用这张封面",
                        Modifier.weight(1f), enabled = !busy,
                    ) {
                        val uri = pendingUri ?: return@Ui2PrimaryButton
                        busy = true
                        error = null
                        scope.launch {
                            try {
                                withContext(Dispatchers.IO) {
                                    CoreCoverStore.setCustomFromUri(
                                        context, scopeKey, uri,
                                    )
                                }
                                onStatus("封面已更换为自定义图")
                                onDismiss()
                            } catch (e: Exception) {
                                error = "保存失败：${e.message ?: "未知错误"}"
                            } finally {
                                busy = false
                            }
                        }
                    }
                    Ui2GhostButton("重选", Modifier.weight(1f)) {
                        pendingUri = null
                        preview = null
                    }
                }
                Spacer(Modifier.height(8.dp))
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Ui2GhostButton("从相册选图", Modifier.weight(1f)) {
                    if (ActivityResultContracts.PickVisualMedia
                            .isPhotoPickerAvailable(context)
                    ) {
                        photoPicker.launch(
                            PickVisualMediaRequest(
                                ActivityResultContracts.PickVisualMedia
                                    .ImageOnly,
                            ),
                        )
                    } else {
                        getContent.launch("image/*")
                    }
                }
                Ui2GhostButton("从文件选图", Modifier.weight(1f)) {
                    getContent.launch("image/*")
                }
            }
            Spacer(Modifier.height(8.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (current != null) {
                    Ui2GhostButton(
                        "恢复默认封面", Modifier.weight(1f),
                        danger = true,
                    ) {
                        CoreCoverStore.clear(context, scopeKey)
                        onStatus("已恢复默认封面")
                        onDismiss()
                    }
                }
                Ui2GhostButton("取消", Modifier.weight(1f)) {
                    onDismiss()
                }
            }
        }
        }
    }
}

/** 预制图缩略：素材在包内显真图，否则莫奈色盘占位。 */
@Composable
private fun PresetThumb(presetId: String, modifier: Modifier) {
    val context = LocalContext.current
    val presetOverride = remember(presetId) {
        CoreCoverOverride(CoreCoverKind.PRESET, presetId)
    }
    val bitmap by produceState<Bitmap?>(
        CoreCoverStore.cachedBitmapFor(context, presetOverride),
        presetId,
    ) {
        if (value == null) {
            value = withContext(Dispatchers.IO) {
                CoreCoverStore.bitmapFor(context, presetOverride)
            }
        }
    }
    // 委托属性不能 smartcast，先落本地 val
    val shownBitmap = bitmap
    if (shownBitmap != null) {
        Image(
            bitmap = shownBitmap.asImageBitmap(),
            contentDescription = "预制封面 $presetId",
            contentScale = ContentScale.Crop,
            modifier = modifier.aspectRatio(1f),
        )
    } else {
        val index = CoreCoverStore.PRESET_IDS.indexOf(presetId)
            .coerceAtLeast(0)
        val palette = CoreCoverEngine.curated[
            index % CoreCoverEngine.curated.size
        ]
        Box(
            modifier.aspectRatio(1f)
                .background(
                    palette.accentColor.copy(
                        alpha = if (Win.isDark) 0.75f else 0.55f,
                    ),
                ),
            contentAlignment = Alignment.Center,
        ) {
            Text(
                "${index + 1}",
                // 封面占位色保留，编号字 mono 换中性墨
                color = Ui2AccentStore.monoOr(
                    if (Win.isDark) {
                        Color(0xFFF5F0E9)
                    } else {
                        Color(0xFF2D2520)
                    },
                    Win.TextMain,
                ),
                fontSize = 16.sp, fontWeight = FontWeight.Bold,
            )
        }
    }
}

/**
 * 覆盖封面图（有覆盖且图可读时显示，返回是否已显示）：
 * 列表/播放/歌单共用，调用方 false 时画程序化封面。
 */
@Composable
internal fun Ui2OverrideCover(
    scopeKey: String,
    modifier: Modifier = Modifier,
): Boolean {
    val context = LocalContext.current
    LaunchedEffect(Unit) { CoreCoverStore.ensureLoaded(context) }
    val overrides by CoreCoverStore.overrides.collectAsState()
    val override = overrides[scopeKey] ?: return false
    val bitmap by produceState<Bitmap?>(
        CoreCoverStore.cachedBitmapFor(context, override),
        scopeKey, override,
    ) {
        if (value == null) {
            value = withContext(Dispatchers.IO) {
                CoreCoverStore.bitmapFor(context, override)
            }
        }
    }
    val shown = bitmap ?: return false
    Image(
        bitmap = shown.asImageBitmap(),
        contentDescription = "封面",
        contentScale = ContentScale.Crop,
        modifier = modifier,
    )
    return true
}
