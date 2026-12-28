package ci.kz.kotiya.midiplayer.ui2

import android.content.Context
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import ci.kz.kotiya.midiplayer.Win
import ci.kz.kotiya.midiplayer.workshop.McPlaysoundScan
import ui.feice.mochi.basic.MochiSurface
import ui.feice.mochi.basic.MochiTextField
import ui.feice.mochi.basic.MochiTextFieldDefaults

/**
 * 文件拆分三档智能 + 自定义（单首/批量/曲库行共用一份）：
 * 均衡 = recommendedSplit 总成本最优档；更少文件 = 每刻
 * 求值 ≤ 2×均衡内文件最少；更轻每tick = 文件 ≤ 2×均衡
 * 内每刻求值最小（与均衡同档时注「已是最轻」）。候选只
 * 在既有 16 档里取，生成口径不变。自定义走文本框草稿，
 * 点「应用自定义」才提交落 custom，范围 10..9000。
 * 旧滑杆 + 16 chips 已退场。
 */
internal enum class Ui2SplitMode(val id: String, val title: String) {
    FEWER("fewer", "更少文件"),
    BALANCED("balanced", "均衡"),
    LIGHTER("lighter", "更轻每tick"),
    CUSTOM("custom", "自定义"),
    ;

    companion object {
        fun fromId(id: String?): Ui2SplitMode? =
            entries.firstOrNull { it.id == id }
    }
}

internal data class Ui2SplitChoice(
    val mode: Ui2SplitMode,
    val cap: Int,
    val estimate: McPlaysoundScan.SplitEstimate,
    val note: String? = null,
) {
    val evalPerTick: Int
        get() = estimate.maxBucketLines + estimate.bucketCount
}

/** 三档约束法求解（纯函数，单首/批量/曲库同口径）。 */
internal fun ui2SplitChoices(
    noteCount: Int,
    durationTicks: Int,
): List<Ui2SplitChoice> {
    val balancedCap = McPlaysoundScan
        .recommendedSplit(noteCount, durationTicks).cap
    val options = McPlaysoundScan.BUCKET_LINE_CAP_OPTIONS.map { cap ->
        cap to McPlaysoundScan.splitEstimate(
            noteCount, durationTicks, bucketLineCap = cap,
        )
    }
    fun evalOf(est: McPlaysoundScan.SplitEstimate): Int =
        est.maxBucketLines + est.bucketCount
    val balancedEst = options.first { it.first == balancedCap }.second
    val balancedEval = evalOf(balancedEst)
    // 更少：每刻 ≤2×均衡内文件最少，同文件取大档
    val fewer = options
        .filter { evalOf(it.second) <= balancedEval * 2 }
        .minWithOrNull(
            compareBy<Pair<Int, McPlaysoundScan.SplitEstimate>> {
                it.second.fileCount
            }.thenByDescending { it.first },
        ) ?: (balancedCap to balancedEst)
    // 更轻：文件 ≤2×均衡内每刻最小，同每刻取文件少者
    val lighter = options
        .filter { it.second.fileCount <= balancedEst.fileCount * 2 }
        .minWithOrNull(
            compareBy<Pair<Int, McPlaysoundScan.SplitEstimate>> {
                evalOf(it.second)
            }.thenBy { it.second.fileCount }
                .thenByDescending { it.first },
        ) ?: (balancedCap to balancedEst)
    return listOf(
        Ui2SplitChoice(Ui2SplitMode.FEWER, fewer.first, fewer.second),
        Ui2SplitChoice(
            Ui2SplitMode.BALANCED, balancedCap, balancedEst,
        ),
        Ui2SplitChoice(
            Ui2SplitMode.LIGHTER, lighter.first, lighter.second,
            note = if (lighter.first == balancedCap) {
                "已是最轻"
            } else {
                null
            },
        ),
    )
}

/** 当前 mode 的有效档（custom 用存的 cap）。 */
internal fun ui2SplitChoiceFor(
    mode: Ui2SplitMode,
    customCap: Int,
    noteCount: Int,
    durationTicks: Int,
): Ui2SplitChoice {
    if (mode == Ui2SplitMode.CUSTOM) {
        val cap = customCap.coerceIn(10, 9000)
        return Ui2SplitChoice(
            mode, cap,
            McPlaysoundScan.splitEstimate(
                noteCount, durationTicks, bucketLineCap = cap,
            ),
        )
    }
    return ui2SplitChoices(noteCount, durationTicks)
        .first { it.mode == mode }
}

/**
 * mode 持久化（workshop prefs）：bucketLineCapMode 存
 * fewer/balanced/lighter/custom；旧 bucketLineCapManual
 * bool 同步保留（非均衡 = true，降级旧版不被自动档
 * 覆盖）。迁移：无 mode 时 manual=true → custom（沿用
 * 已存 cap），否则 balanced。
 */
internal object Ui2SplitModeStore {
    fun loadMode(context: Context): Ui2SplitMode {
        val prefs = context.getSharedPreferences(
            "workshop", Context.MODE_PRIVATE,
        )
        val saved = runCatching {
            prefs.getString("bucketLineCapMode", null)
        }.getOrNull()
        Ui2SplitMode.fromId(saved)?.let { return it }
        val manual = runCatching {
            prefs.getBoolean("bucketLineCapManual", false)
        }.getOrDefault(false)
        return if (manual) {
            Ui2SplitMode.CUSTOM
        } else {
            Ui2SplitMode.BALANCED
        }
    }

    fun loadCap(context: Context): Int {
        val prefs = context.getSharedPreferences(
            "workshop", Context.MODE_PRIVATE,
        )
        return runCatching {
            prefs.getInt(
                "bucketLineCap",
                McPlaysoundScan.RECOMMENDED_BUCKET_LINE_CAP,
            )
        }.getOrDefault(
            McPlaysoundScan.RECOMMENDED_BUCKET_LINE_CAP,
        ).coerceIn(10, 9000)
    }

    /** 选档落盘：mode + 有效 cap + 旧 bool 同步。 */
    fun save(context: Context, mode: Ui2SplitMode, cap: Int) {
        context.getSharedPreferences(
            "workshop", Context.MODE_PRIVATE,
        ).edit()
            .putString("bucketLineCapMode", mode.id)
            .putInt("bucketLineCap", cap.coerceIn(10, 9000))
            .putBoolean(
                "bucketLineCapManual",
                mode != Ui2SplitMode.BALANCED,
            ).apply()
    }

    /** 智能档随歌重算只更新有效 cap，mode/旧 bool 不动。 */
    fun saveEffectiveCap(context: Context, cap: Int) {
        context.getSharedPreferences(
            "workshop", Context.MODE_PRIVATE,
        ).edit()
            .putInt("bucketLineCap", cap.coerceIn(10, 9000))
            .apply()
    }
}

/**
 * 拆分选择器：三档智能卡（每卡显每桶行/约文件/每刻
 * 行）+ 自定义文本框草稿提交。智能档随当前曲目重算，
 * 有效 cap 经 [onEffectiveCap] 同步给生成侧；选档经
 * [onSelect] 落 mode。颜色由调用方给（工坊卡内墨 /
 * 曲库 Win 墨），命中区 ≥48 不动。
 */
@Composable
internal fun Ui2SplitModePicker(
    noteCount: Int,
    durationTicks: Int,
    mode: Ui2SplitMode,
    cap: Int,
    ink: Color,
    dim: Color,
    warn: Color,
    fieldFill: Color,
    onSelect: (Ui2SplitMode, Int) -> Unit,
    onEffectiveCap: (Int) -> Unit,
) {
    val choices = remember(noteCount, durationTicks) {
        ui2SplitChoices(noteCount, durationTicks)
    }
    val recommendation = remember(noteCount, durationTicks) {
        McPlaysoundScan.recommendedSplit(noteCount, durationTicks)
    }
    val current = if (mode == Ui2SplitMode.CUSTOM) {
        ui2SplitChoiceFor(mode, cap, noteCount, durationTicks)
    } else {
        choices.first { it.mode == mode }
    }
    // 智能档有效 cap 随歌同步生成侧（无歌不落盘污染默认）
    LaunchedEffect(mode, current.cap, noteCount) {
        if (mode != Ui2SplitMode.CUSTOM &&
            noteCount > 0 && cap != current.cap
        ) {
            onEffectiveCap(current.cap)
        }
    }
    var draft by remember(mode, cap) {
        mutableStateOf(
            if (mode == Ui2SplitMode.CUSTOM) {
                cap.toString()
            } else {
                current.cap.toString()
            },
        )
    }
    var draftError by remember { mutableStateOf<String?>(null) }
    Column(Modifier.fillMaxWidth()) {
        Row(Modifier.fillMaxWidth()) {
            Text(
                "生成文件拆分",
                color = ink, fontSize = 13.sp,
                fontWeight = FontWeight.Bold,
                modifier = Modifier.weight(1f),
            )
            Text(
                "约 ${current.estimate.fileCount} 个文件",
                color = ink, fontSize = 13.sp,
                fontWeight = FontWeight.Bold,
            )
        }
        Text(
            "${current.estimate.bucketCount} 桶 · " +
                "共 ${current.estimate.totalLines} 行 · " +
                "单文件最多 ${current.estimate.maxBucketLines} 行 · " +
                "每桶 ${current.cap} 行",
            color = dim, fontSize = 12.sp,
        )
        Spacer(Modifier.height(8.dp))
        BoxWithConstraints(Modifier.fillMaxWidth()) {
            val card: @Composable (Ui2SplitChoice, Modifier) -> Unit =
                { choice, cardModifier ->
                    val selected = mode == choice.mode
                    MochiSurface(
                        modifier = cardModifier
                            .heightIn(min = 48.dp)
                            .border(
                                if (selected) 1.5.dp else 0.dp,
                                if (selected) {
                                    Win.Accent
                                } else {
                                    Color.Transparent
                                },
                                Ui2InnerShape,
                            )
                            .semantics(mergeDescendants = true) {
                                contentDescription =
                                    "${choice.mode.title}，" +
                                        "每桶 ${choice.cap} 行，" +
                                        "约 ${choice.estimate.fileCount} " +
                                        "个文件，每刻 " +
                                        "${choice.evalPerTick} 行"
                                stateDescription = if (selected) {
                                    "已选中"
                                } else {
                                    "未选中"
                                }
                            },
                        shape = Ui2InnerShape,
                        // 选中 tint 玻璃、未选玻璃填充层，
                        // 不再纯黑选中
                        color = if (selected) {
                            Win.Accent.copy(alpha = 0.28f)
                        } else {
                            Win.GlassFill
                        },
                        contentColor = ink,
                        onClick = {
                            draftError = null
                            onSelect(choice.mode, choice.cap)
                        },
                    ) {
                        Column(
                            Modifier.fillMaxWidth()
                                .padding(
                                    horizontal = 12.dp,
                                    vertical = 10.dp,
                                ),
                        ) {
                            Text(
                                choice.mode.title +
                                    (choice.note?.let { " · $it" }
                                        ?: ""),
                                color = ink, fontSize = 13.sp,
                                fontWeight = FontWeight.Bold,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            Text(
                                "每桶 ${choice.cap} 行",
                                color = dim, fontSize = 12.sp,
                                maxLines = 1,
                            )
                            Text(
                                "约 ${choice.estimate.fileCount} " +
                                    "个文件 · 每刻 " +
                                    "${choice.evalPerTick} 行",
                                color = dim, fontSize = 12.sp,
                                maxLines = 2,
                            )
                        }
                    }
                }
            if (maxWidth < 420.dp) {
                Column(
                    verticalArrangement =
                        Arrangement.spacedBy(8.dp),
                ) {
                    for (choice in choices) {
                        card(choice, Modifier.fillMaxWidth())
                    }
                }
            } else {
                Row(
                    horizontalArrangement =
                        Arrangement.spacedBy(8.dp),
                ) {
                    for (choice in choices) {
                        card(choice, Modifier.weight(1f))
                    }
                }
            }
        }
        Spacer(Modifier.height(8.dp))
        Row(Modifier.fillMaxWidth()) {
            MochiTextField(
                value = draft,
                onValueChange = { value ->
                    draft = value.filter { it.isDigit() }
                        .take(4)
                    draftError = null
                },
                modifier = Modifier.weight(1f)
                    .semantics {
                        contentDescription =
                            "自定义每桶行数，10 到 9000"
                    },
                placeholder = "自定义每桶行数（10–9000）",
                singleLine = true,
                clearButton = false,
                textStyle = TextStyle(
                    color = ink, fontSize = 14.sp,
                ),
                colors = MochiTextFieldDefaults.colors(
                    container = fieldFill,
                    content = ink,
                    placeholder = dim,
                    cursor = ink,
                    icon = dim,
                    supporting = dim,
                ),
            )
            Spacer(Modifier.width(8.dp))
            Ui2GhostButton(
                if (mode == Ui2SplitMode.CUSTOM) {
                    "已用自定义"
                } else {
                    "应用自定义"
                },
            ) {
                val value = draft.toIntOrNull()
                if (value == null || value !in 10..9000) {
                    draftError =
                        "每桶行数填 10–9000 的整数"
                } else {
                    draftError = null
                    onSelect(Ui2SplitMode.CUSTOM, value)
                }
            }
        }
        val hint = draftError
            ?: current.estimate.warning
            ?: recommendation.reason
        Text(
            hint,
            color = if (
                draftError != null ||
                current.estimate.warning != null
            ) {
                warn
            } else {
                dim
            },
            fontSize = 12.sp,
        )
    }
}
