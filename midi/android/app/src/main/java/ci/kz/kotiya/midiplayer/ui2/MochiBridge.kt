package ci.kz.kotiya.midiplayer.ui2

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.heightIn
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.collections.immutable.persistentListOf
import ui.feice.mochi.basic.MochiButton
import ui.feice.mochi.basic.MochiButtonStyle
import ui.feice.mochi.basic.MochiChip
import ui.feice.mochi.basic.MochiSegmentedControl
import ui.feice.mochi.basic.MochiSegmentedDefaults

/**
 * Mochi Compose 桥接层（27.8.8 第一批）：库组件进窗口内容区，
 * 窗口系统（拖动/缩放/红绿灯/Dock/开始菜单）保留原实现不碰。
 * 桥接只做三件事：保原高度档位、保防连点守卫、保文案语义；
 * 动效/玻璃/圆角/按压反馈由库给（果冻滑块、径向高光、G2 圆角），
 * 比旧自绘胶囊更好。库无对应组件的功能一律保留原实现，一项不少。
 */

/** 主按钮（原 Ui2PrimaryButton 档位：高 56、守卫 500ms）。 */
@Composable
internal fun MochiPrimaryButton(text: String, onClick: () -> Unit) {
    val guard = remember { Ui2ClickGuard(500L) }
    MochiButton(
        onClick = { if (guard.tryAcquire()) onClick() },
        style = MochiButtonStyle.ProminentGlass,
        minHeight = 56.dp,
        contentPadding = PaddingValues(horizontal = 16.dp, vertical = 0.dp),
    ) {
        Text(text, fontSize = 14.sp, fontWeight = FontWeight.Bold, maxLines = 1)
    }
}

/** 次按钮（原 Ui2GhostButton 档位：高 44、守卫 350ms）。 */
@Composable
internal fun MochiGhostButton(text: String, onClick: () -> Unit) {
    val guard = remember { Ui2ClickGuard(350L) }
    MochiButton(
        onClick = { if (guard.tryAcquire()) onClick() },
        style = MochiButtonStyle.Glass,
        minHeight = 44.dp,
        contentPadding = PaddingValues(horizontal = 16.dp, vertical = 0.dp),
    ) {
        Text(text, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
    }
}

/** 入口胶囊（原歌单·工具：高 48 与筛选行同高，补 350ms 守卫）。 */
@Composable
internal fun MochiEntryButton(text: String, onClick: () -> Unit) {
    val guard = remember { Ui2ClickGuard(350L) }
    MochiButton(
        onClick = { if (guard.tryAcquire()) onClick() },
        style = MochiButtonStyle.Glass,
        minHeight = 48.dp,
        contentPadding = PaddingValues(horizontal = 16.dp, vertical = 0.dp),
    ) {
        Text(text, fontSize = 13.sp, fontWeight = FontWeight.Bold, maxLines = 1)
    }
}

/**
 * 筛选分段（原三颗 large chip：视觉高 48、守卫 250ms）。
 * 库分段果冻滑块+拖尾+滑选触感，窄窗自适应宽、宽窗不拉满整行
 * （不传 fillMaxWidth，按最长文案收拢，平板平铺左栏不挤爆）。
 */
@Composable
internal fun MochiFilterSegmented(
    labels: List<String>,
    selectedIndex: Int,
    onSelect: (Int) -> Unit,
) {
    val guard = remember { Ui2ClickGuard(250L) }
    MochiSegmentedControl(
        selectedIndex = selectedIndex,
        onSelect = { if (guard.tryAcquire()) onSelect(it) },
        items = persistentListOf(*labels.toTypedArray()),
        behavior = MochiSegmentedDefaults.behavior(
            height = 48.dp,
            segmentPadding = 16.dp,
        ),
    )
}

/** 动作 chip（回收站等非筛选动作：不进分段，触控区保 48）。 */
@Composable
internal fun MochiActionChip(text: String, onClick: () -> Unit) {
    val guard = remember { Ui2ClickGuard(250L) }
    Box(
        Modifier.heightIn(min = 48.dp),
        contentAlignment = Alignment.Center,
    ) {
        MochiChip(
            label = text,
            selected = false,
            onClick = { if (guard.tryAcquire()) onClick() },
        )
    }
}
