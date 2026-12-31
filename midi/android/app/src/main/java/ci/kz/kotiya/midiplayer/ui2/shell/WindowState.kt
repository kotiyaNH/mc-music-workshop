package ci.kz.kotiya.midiplayer.ui2.shell

import android.content.Context
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import org.json.JSONArray
import org.json.JSONObject

/**
 * ui2 窗口种类：与 iOS 功能同步口径（曲库/工坊/搜索音色/中控台
 * 为主入口，音轨/卷帘/混音/五线谱/编辑器/走带为工作窗）。
 * 安卓形态是多窗口桌面，种类即窗口，不做单页 Tab。
 */
enum class Win2Kind(val title: String, val minWidthDp: Float, val minHeightDp: Float) {
    LIBRARY("曲库", 320f, 360f),
    WORKSHOP("MC 工坊", 360f, 400f),
    SEARCH("搜索与音色", 320f, 360f),
    CONTROL("中控台", 320f, 360f),
    TRANSPORT("走带", 340f, 320f),
    // DAW 最小高按固定堆叠算：混音 300 时轨道区只剩约
    // 12dp（标题+工具栏+主控条吃完），音轨/卷帘 300
    // 不足一行 144dp 轨道；提到能放下框架的下限。
    PROJECT("音轨", 340f, 380f),
    ROLL("钢琴卷帘", 360f, 380f),
    MIXER("混音台", 340f, 460f),
    SCORE("五线谱", 340f, 320f),
    LYRICS("歌词与和弦", 320f, 380f),
    EDITOR("MIDI 编辑器", 360f, 360f),
    SOUND("音色", 320f, 340f),
    SETTINGS("设置", 340f, 380f),
    ABOUT("关于 MC音乐工坊", 300f, 320f),
    LICENSE("许可证", 300f, 320f),
    HELP("使用说明", 300f, 320f),
}

/** keep-visible：窗口拖入四周隐藏区后屏内至少露出的 dp 数
 *  （kotiya 定量约 64dp，标题栏/边缘热区可抓回）。 */
internal const val Win2KeepVisibleDp = 64f

/** 上出屏时标题栏至少留在屏内的 dp 数（标题可达可抓）。 */
internal const val Win2TitleKeepDp = 32f

/** 松手吸附阈值 dp（拖动/缩放中不吸，只松手吸）。 */
internal const val Win2SnapDp = 8f

/**
 * 窗口几何：桌面占比（虚拟桌面坐标，可为负/大于 1）。
 * 活动范围 = 屏幕 + 四周隐藏区域：可大部分拖出屏，
 * 只保 keep-visible 一部分在屏内仍可拖回，不锁死。
 */
data class Win2Rect(val x: Float, val y: Float, val w: Float, val h: Float) {
    /**
     * keep-visible 钳制：宽高不小于最小尺寸、不大于虚拟
     * 桌面跨度；位置只夹到「屏内至少露 [keepX]/[keepY]」
     * （x ∈ [keepX-w, 1-keepX]，y 上限为 Dock 安全线
     * [maxBottom] 上方露 keepY、下限 [minY] 保标题栏可达），
     * 不把出屏窗口拉回屏内。keep 为 0 时退化为旧整窗屏内。
     */
    fun clamped(
        minW: Float,
        minH: Float,
        maxBottom: Float = 1f,
        keepX: Float = 0f,
        keepY: Float = 0f,
        minY: Float = 0f,
    ): Win2Rect {
        // 非有限兜底：NaN/Infinity 进 coerceIn 原样放行，
        // 窗口几何变 NaN 后布局/命中全坏且落盘污染；
        // 入口先净化（位置回 0、尺寸回最小档再钳）。
        val bottom = (maxBottom.takeIf { it.isFinite() } ?: 1f)
            .coerceIn(0.2f, 1f)
        val kx = (keepX.takeIf { it.isFinite() } ?: 0f)
            .coerceIn(0f, 0.5f)
        val ky = (keepY.takeIf { it.isFinite() } ?: 0f)
            .coerceIn(0f, 0.5f)
        val safeMinY = minY.takeIf { it.isFinite() } ?: 0f
        val maxW = 2f - 2f * kx
        // 高上限与缩放底边虚拟界（bottom+1-ky）减标题下限同源
        val maxH = (1f + bottom - ky - safeMinY)
            .coerceAtLeast(0.05f)
        val safeMinW = (minW.takeIf { it.isFinite() } ?: 0.05f)
            .coerceIn(0.05f, maxW)
        val safeMinH = (minH.takeIf { it.isFinite() } ?: 0.05f)
            .coerceIn(0.05f, maxH)
        val cw = (w.takeIf { it.isFinite() } ?: safeMinW)
            .coerceIn(safeMinW, maxW)
        val ch = (h.takeIf { it.isFinite() } ?: safeMinH)
            .coerceIn(safeMinH, maxH)
        val xLo = kx - cw
        val xHi = (1f - kx).coerceAtLeast(xLo)
        val yLo = maxOf(safeMinY, ky - ch)
        val yHi = (bottom - ky).coerceAtLeast(yLo)
        return Win2Rect(
            (x.takeIf { it.isFinite() } ?: 0f)
                .coerceIn(xLo, xHi),
            (y.takeIf { it.isFinite() } ?: 0f)
                .coerceIn(yLo, yHi),
            cw, ch,
        )
    }
}

/**
 * 窗口管理器下发（27.8.7）：面板内明示入口（如混音台
 * 「全屏/还原」钮）经此调 toggleMaximize，与标题栏
 * 绿钮/双击同一路径；壳外组合为 null，入口自动隐藏。
 */
val LocalWin2Manager = compositionLocalOf<Win2Manager?> { null }

data class Win2State(
    val rect: Win2Rect,
    val open: Boolean = false,
    val minimized: Boolean = false,
    val maximized: Boolean = false,
    val z: Int = 0,
)

/**
 * 窗口管理器：开/关/最小化/最大化/置顶/拖动/缩放 + 布局持久化。
 * 布局存 SharedPreferences `ui2_shell/window_layout_v2_tablet`（相对坐标
 * JSON），损坏或旧版自动回默认，不锁死。设置窗永远可从开始菜单开。
 */
class Win2Manager(context: Context) {
    private val prefs = context.applicationContext
        .getSharedPreferences("ui2_shell", Context.MODE_PRIVATE)
    private var zTop = 0
    private var desktopWidthDp = 1280f
    private var desktopHeightDp = 800f
    private var hasDesktopSize = false
    private var restoredLayout = false

    val windows = mutableStateMapOf<Win2Kind, Win2State>()
    var focused by mutableStateOf<Win2Kind?>(null)
        private set

    /** 正在拖动/缩放的窗：其它窗据此冻结 blur（不重录），
     *  拖动窗自身降采样录制（windowGlassBlur 既有口径）。 */
    var draggingKind by mutableStateOf<Win2Kind?>(null)
        private set

    fun setDragging(kind: Win2Kind, active: Boolean) {
        draggingKind = when {
            active -> kind
            draggingKind == kind -> null
            else -> draggingKind
        }
    }

    /** 设置窗锚点：中控「回收站与同步」与「设置」同开
     *  SETTINGS 时靠锚点区分落点分类（files=文件分类，
     *  内含回收站与同步包）；设置面板消费后清锚点，
     *  普通开设置不带锚点、停在上次分类。 */
    var settingsAnchor by mutableStateOf<String?>(null)
        private set

    fun openSettings(anchor: String?) {
        settingsAnchor = anchor
        open(Win2Kind.SETTINGS)
    }

    fun consumeSettingsAnchor(): String? {
        val anchor = settingsAnchor
        settingsAnchor = null
        return anchor
    }

    /**
     * 任务栏成员制（真任务栏）：固定四窗恒在 + 打开过的窗
     * 加入后持久化；关窗/最小化不丢图标（已关闭最淡无条，
     * 点按重开），非固定且已关闭的窗长按可移除。成员顺序
     * 即加入顺序，重启按存档恢复，不随开/关重排跳位。
     */
    var taskbarMembers by mutableStateOf<List<Win2Kind>>(PinnedKinds)
        private set

    /** 最近最小化的窗：壳层据此弹「已最小化，点任务栏图标
     *  还原」提示条（可点还原）；还原/关闭/超时即清。 */
    var lastMinimized by mutableStateOf<Win2Kind?>(null)
        private set

    /** 任务栏图标中心（桌面 dp 坐标）：Dock 布局时上报，
     *  Genie 最小化/还原动画飞向对应图标，不飞底部中央。 */
    val taskbarIconCenters =
        mutableStateMapOf<Win2Kind, Pair<Float, Float>>()

    fun reportTaskbarIcon(kind: Win2Kind, centerXDp: Float, centerYDp: Float) {
        val old = taskbarIconCenters[kind]
        if (old == null ||
            kotlin.math.abs(old.first - centerXDp) > 0.5f ||
            kotlin.math.abs(old.second - centerYDp) > 0.5f
        ) {
            taskbarIconCenters[kind] = centerXDp to centerYDp
        }
    }

    fun clearMinimizeHint() {
        lastMinimized = null
    }

    /** 长按移除任务栏图标：只许非固定且已关闭（开着/最小化
     *  的窗移除会丢还原入口，菜单侧也不列此项）。 */
    fun removeFromTaskbar(kind: Win2Kind) {
        if (kind in PinnedKinds || state(kind).open) return
        if (kind !in taskbarMembers) return
        taskbarMembers = taskbarMembers - kind
        persistTaskbarMembers()
    }

    private fun ensureTaskbarMember(kind: Win2Kind) {
        if (kind !in taskbarMembers) {
            taskbarMembers = taskbarMembers + kind
            persistTaskbarMembers()
        }
    }

    private fun persistTaskbarMembers() {
        runCatching {
            prefs.edit().putString(
                "taskbar_members_v1",
                taskbarMembers.joinToString(",") { it.name },
            ).apply()
        }
    }

    private fun restoreTaskbarMembers() {
        val saved = prefs.getString("taskbar_members_v1", null)
            ?.split(",")
            ?.mapNotNull { name ->
                Win2Kind.entries.firstOrNull { it.name == name.trim() }
            }
            .orEmpty()
        // 固定四窗恒在最前；存档成员与当前开着的窗并入
        // （旧版无成员存档时，开着的窗即任务栏成员）。
        val openKinds = Win2Kind.entries.filter { state(it).open }
        taskbarMembers = (PinnedKinds + saved + openKinds).distinct()
    }

    init {
        restore()
        restoreTaskbarMembers()
        if (windows.values.none { it.open }) {
            open(Win2Kind.LIBRARY)
        }
    }

    /**
     * 桌面尺寸变化（旋转/分屏/折叠展开）：仍停留在旧档默认位置的
     * 窗口换到新档默认平铺位，用户手动拖过的窗口原样保留相对坐标。
     * 首次上报：管理器以写死 1280×800 初始化并已开曲库，竖屏
     * 平板首启旧版把横屏默认位硬套到竖屏（宽被钳 320、高近
     * 全屏贴左）。无存档时全部窗口必是默认位，直接迁移；
     * 有存档时只迁移恰停在任一朝向默认位、且新朝向/档位
     * 已变的窗口，用户拖过的原样保留。
     */
    fun updateDesktopSize(widthDp: Float, heightDp: Float) {
        if (!widthDp.isFinite() || !heightDp.isFinite() ||
            widthDp <= 0f || heightDp <= 0f
        ) return
        val newLandscape = widthDp >= heightDp
        fun nearDefault(
            rect: Win2Rect,
            landscape: Boolean,
            w: Float,
            h: Float,
            kind: Win2Kind,
        ): Boolean {
            val d = defaultRect(kind, landscape, w, h)
            return listOf(
                rect.x - d.x, rect.y - d.y,
                rect.w - d.w, rect.h - d.h,
            ).all { kotlin.math.abs(it) < 0.006f }
        }
        var migrated = false
        if (!hasDesktopSize) {
            for ((kind, s) in windows.toMap()) {
                if (s.maximized) continue
                val atOldDefault = !restoredLayout ||
                    nearDefault(s.rect, true, 1280f, 800f, kind) &&
                    (!newLandscape ||
                        widthTier(widthDp) != widthTier(1280f)) ||
                    nearDefault(s.rect, false, 800f, 1100f, kind) &&
                    (newLandscape ||
                        widthTier(widthDp) != widthTier(800f))
                if (atOldDefault) {
                    windows[kind] = s.copy(
                        rect = defaultRect(
                            kind, newLandscape, widthDp, heightDp,
                        ),
                    )
                    migrated = true
                }
            }
        } else if (
            newLandscape != (desktopWidthDp >= desktopHeightDp) ||
            widthTier(widthDp) != widthTier(desktopWidthDp)
        ) {
            val oldLandscape = desktopWidthDp >= desktopHeightDp
            for ((kind, s) in windows.toMap()) {
                if (s.maximized) continue
                if (nearDefault(
                        s.rect, oldLandscape,
                        desktopWidthDp, desktopHeightDp, kind,
                    )
                ) {
                    windows[kind] = s.copy(
                        rect = defaultRect(
                            kind, newLandscape, widthDp, heightDp,
                        ),
                    )
                    migrated = true
                }
            }
        }
        desktopWidthDp = widthDp
        desktopHeightDp = heightDp
        hasDesktopSize = true
        if (migrated) persist()
    }

    private fun widthTier(widthDp: Float): Int = when {
        widthDp < ShellTokens.TabletMinWidthDp -> 0
        widthDp < ShellTokens.TabletLandscapeWidthDp -> 1
        widthDp < ShellTokens.LargeTabletWidthDp -> 2
        else -> 3
    }

    /**
     * 按当前桌面做 keep-visible 钳制：屏内至少露
     * [Win2KeepVisibleDp]、标题栏上出屏至少留
     * [Win2TitleKeepDp]；已出屏停放的窗口不拉回。
     */
    fun clampForDesktop(kind: Win2Kind, rect: Win2Rect): Win2Rect =
        rect.clamped(
            minW = kind.minWidthDp / desktopWidthDp,
            minH = kind.minHeightDp / desktopHeightDp,
            maxBottom = bottomLimit(desktopHeightDp),
            keepX = Win2KeepVisibleDp / desktopWidthDp,
            keepY = Win2KeepVisibleDp / desktopHeightDp,
            minY = -(ShellTokens.TitleBarHeight.value -
                Win2TitleKeepDp) / desktopHeightDp,
        )

    fun state(kind: Win2Kind): Win2State =
        windows[kind] ?: Win2State(
            defaultRect(
                kind, desktopWidthDp >= desktopHeightDp,
                desktopWidthDp, desktopHeightDp,
            ),
        )

    fun open(kind: Win2Kind) {
        ensureTaskbarMember(kind)
        if (lastMinimized == kind) lastMinimized = null
        val s = state(kind)
        // 旧布局/异朝向默认位可能小于最小尺寸或压进 Dock 区，开窗先归一
        windows[kind] = s.copy(
            rect = clampForDesktop(kind, s.rect),
            open = true, minimized = false, z = ++zTop,
        )
        focused = kind
        persist()
    }

    fun close(kind: Win2Kind) {
        // 关窗不丢任务栏图标（成员制）：只清最小化提示
        if (lastMinimized == kind) lastMinimized = null
        val s = state(kind)
        windows[kind] = s.copy(open = false, minimized = false, maximized = false)
        if (focused == kind) {
            // z 归一化到 0..n：旧存档累计的大 z 不带进新会话
            val ordered = windows.entries.sortedBy { it.value.z }
            ordered.forEachIndexed { index, entry ->
                windows[entry.key] = entry.value.copy(z = index)
            }
            zTop = ordered.size
            focused = windows.entries
                .filter { it.value.open && !it.value.minimized }
                .maxByOrNull { it.value.z }?.key
        }
        persist()
    }

    fun minimize(kind: Win2Kind) {
        val s = state(kind)
        if (!s.open || s.minimized) return
        ensureTaskbarMember(kind)
        // maximized 原样保留：全屏最小化后点任务栏图标
        // 经 dockTap->open 还原回全屏，不降成普通窗
        windows[kind] = s.copy(minimized = true)
        lastMinimized = kind
        if (focused == kind) {
            focused = windows.entries
                .filter { it.value.open && !it.value.minimized }
                .maxByOrNull { it.value.z }?.key
        }
        persist()
    }

    /** Dock 点按：未开则开，最小化则还原，聚焦中则最小化，否则置顶。 */
    fun dockTap(kind: Win2Kind) {
        val s = state(kind)
        when {
            !s.open || s.minimized -> open(kind)
            focused == kind -> minimize(kind)
            else -> focus(kind)
        }
    }

    fun focus(kind: Win2Kind) {
        val s = state(kind)
        if (!s.open) {
            open(kind)
            return
        }
        // 已聚焦不涨 z 不写盘：整窗 onPress 每次点按都调
        // focus，旧版 z 无限涨+全量 JSON 写盘，累计够多
        // 窗口盖过 Dock/开始菜单的固定 z
        if (focused == kind && !s.minimized) return
        if (lastMinimized == kind) lastMinimized = null
        windows[kind] = s.copy(minimized = false, z = ++zTop)
        focused = kind
        persist()
    }

    fun toggleMaximize(kind: Win2Kind) {
        val s = state(kind)
        // open 守卫：已关闭的窗不许被菜单/双击残留回调
        // 设成 maximized+focused 的幽灵窗
        if (!s.open) return
        if (lastMinimized == kind) lastMinimized = null
        windows[kind] = s.copy(maximized = !s.maximized, minimized = false, z = ++zTop)
        focused = kind
        persist()
    }

    fun move(kind: Win2Kind, rect: Win2Rect) {
        val s = state(kind)
        windows[kind] = s.copy(rect = clampForDesktop(kind, rect))
    }

    /**
     * 拖动结束吸附：左/右/居中/中线对齐与贴顶/贴 Dock 安全线，
     * [Win2SnapDp] 内吸住，边距统一 PageMargin。拖动中不吸
     * （不粘手不跳变）；出屏停放远离吸附目标时不拉回。
     */
    fun snapWindow(kind: Win2Kind) {
        val s = state(kind)
        if (s.maximized) return
        val r = clampForDesktop(kind, s.rect)
        val marginX = ShellTokens.PageMargin.value / desktopWidthDp
        val marginY = ShellTokens.PageMargin.value / desktopHeightDp
        val bottom = bottomLimit(desktopHeightDp)
        val snapX = Win2SnapDp / desktopWidthDp
        val snapY = Win2SnapDp / desktopHeightDp
        fun nearest(value: Float, targets: List<Float>, threshold: Float): Float =
            targets.minByOrNull { kotlin.math.abs(value - it) }
                ?.takeIf { kotlin.math.abs(value - it) <= threshold } ?: value
        val x = nearest(
            r.x,
            listOf(marginX, 0.5f - r.w, 0.5f - r.w / 2f, 0.5f, 1f - marginX - r.w),
            snapX,
        )
        val y = nearest(
            r.y,
            listOf(marginY, (bottom - r.h) / 2f, bottom - r.h),
            snapY,
        )
        windows[kind] = s.copy(rect = clampForDesktop(kind, r.copy(x = x, y = y)))
    }

    fun commitLayout() = persist()

    fun resetLayout(landscape: Boolean) {
        for (kind in Win2Kind.entries) {
            val s = state(kind)
            windows[kind] = s.copy(
                rect = defaultRect(kind, landscape, desktopWidthDp, desktopHeightDp),
                maximized = false,
            )
        }
        persist()
    }

    private fun persist() {
        runCatching {
            val arr = JSONArray()
            for ((kind, s) in windows) {
                arr.put(
                    JSONObject()
                        .put("kind", kind.name)
                        .put("x", s.rect.x.toDouble())
                        .put("y", s.rect.y.toDouble())
                        .put("w", s.rect.w.toDouble())
                        .put("h", s.rect.h.toDouble())
                        .put("open", s.open)
                        .put("min", s.minimized)
                        .put("max", s.maximized)
                        .put("z", s.z),
                )
            }
            prefs.edit().putString("window_layout_v2_tablet", arr.toString()).apply()
        }
    }

    private fun restore() {
        val raw = prefs.getString("window_layout_v2_tablet", null) ?: return
        runCatching {
            val arr = JSONArray(raw)
            for (i in 0 until arr.length()) {
                val o = arr.getJSONObject(i)
                val kind = Win2Kind.entries
                    .firstOrNull { it.name == o.optString("kind") } ?: continue
                // 恢复不钳位置：出屏停放的布局原样回来，
                // 显示层 keep-visible 钳制保可抓回；只防
                // 非有限/退化尺寸把窗口弄没。
                val rect = Win2Rect(
                    o.optDouble("x", 0.1).toFloat()
                        .takeIf { it.isFinite() } ?: 0.1f,
                    o.optDouble("y", 0.1).toFloat()
                        .takeIf { it.isFinite() } ?: 0.1f,
                    o.optDouble("w", 0.6).toFloat()
                        .takeIf { it.isFinite() }
                        ?.coerceIn(0.05f, 2f) ?: 0.6f,
                    o.optDouble("h", 0.7).toFloat()
                        .takeIf { it.isFinite() }
                        ?.coerceIn(0.05f, 2f) ?: 0.7f,
                )
                val z = o.optInt("z", 0)
                zTop = maxOf(zTop, z)
                windows[kind] = Win2State(
                    rect = rect,
                    open = o.optBoolean("open", false),
                    minimized = o.optBoolean("min", false),
                    maximized = o.optBoolean("max", false),
                    z = z,
                )
            }
            // z 归一化到 0..n-1 再定焦点：旧存档累计的
            // 大 z 不带进新会话，免得涨过 Dock/开始菜单
            // 的固定 z（1_000_000 起）盖住底栏抢触摸
            val ordered = windows.entries.sortedBy { it.value.z }
            ordered.forEachIndexed { index, entry ->
                windows[entry.key] = entry.value.copy(z = index)
            }
            zTop = ordered.size
            focused = windows.entries
                .filter { it.value.open && !it.value.minimized }
                .maxByOrNull { it.value.z }?.key
            restoredLayout = true
        }.onFailure { windows.clear() }
    }

    companion object {
        /** 任务栏固定四窗（恒在，不可移除）。 */
        val PinnedKinds: List<Win2Kind> = listOf(
            Win2Kind.LIBRARY, Win2Kind.WORKSHOP,
            Win2Kind.SEARCH, Win2Kind.CONTROL,
        )

        /** 窗口底边贴线（相对坐标）：Dock 顶边上方 4dp，可拖贴底栏、不进 Dock 后。 */
        fun bottomLimit(desktopHeightDp: Float): Float =
            if (desktopHeightDp > 0f) {
                (1f - ShellTokens.WindowBottomInset.value / desktopHeightDp)
                    .coerceIn(0.5f, 1f)
            } else {
                0.875f
            }

        /**
         * 显示矩形单源：最大化或手机形态铺满（边距
         * PageMargin、底贴 Dock 安全线），否则存档 rect
         * 做 keep-visible 钳制。WindowFrame 绘制与
         * ShellRoot 遮挡判定共用，形态只认调用方传入的
         * 同一形态值（LocalPhoneForm），不再各按桌面宽
         * 猜（旧 Frame 用 desktopWidthDp in 1f..599f，
         * 与壳层短边判定在分屏/折叠时互相打架）。
         */
        fun effectiveRect(
            kind: Win2Kind,
            state: Win2State,
            phoneForm: Boolean,
            desktopWidthDp: Float,
            desktopHeightDp: Float,
        ): Win2Rect {
            val bottomLimit = bottomLimit(desktopHeightDp)
            if (state.maximized || phoneForm) {
                if (desktopWidthDp > 0f && desktopHeightDp > 0f) {
                    val marginDp = ShellTokens.PageMargin.value
                    return Win2Rect(
                        marginDp / desktopWidthDp,
                        marginDp / desktopHeightDp,
                        (desktopWidthDp - marginDp * 2f) /
                            desktopWidthDp,
                        bottomLimit - marginDp / desktopHeightDp,
                    )
                }
                return Win2Rect(0.01f, 0.01f, 0.98f, 0.86f)
            }
            val minW = if (desktopWidthDp > 0f) {
                (kind.minWidthDp / desktopWidthDp).coerceAtMost(1f)
            } else {
                0.3f
            }
            val minH = if (desktopHeightDp > 0f) {
                (kind.minHeightDp / desktopHeightDp)
                    .coerceAtMost(bottomLimit)
            } else {
                0.3f
            }
            val keepX = if (desktopWidthDp > 0f) {
                Win2KeepVisibleDp / desktopWidthDp
            } else {
                0f
            }
            val keepY = if (desktopHeightDp > 0f) {
                Win2KeepVisibleDp / desktopHeightDp
            } else {
                0f
            }
            val minY = if (desktopHeightDp > 0f) {
                -(ShellTokens.TitleBarHeight.value -
                    Win2TitleKeepDp) / desktopHeightDp
            } else {
                0f
            }
            return state.rect.clamped(
                minW, minH, bottomLimit, keepX, keepY, minY,
            )
        }

        /**
         * 默认布局按屏宽分档、dp 定宽（不按比例硬拉）：
         * - 横屏 >=840 / 竖屏 >=780：曲库·音轨左栏 + 工坊·混音右栏
         *   真平铺（两栏加间隙恰好铺满，互不重叠），大屏两栏封顶
         *   后整对居中，桌面两侧留白给图标/小部件；
         * - 竖屏 600..779 与横屏 <840：单窗居中近全宽，不假装双栏
         *   （两窗最小宽之和已超过可用宽，硬排必然重叠）；
         * - 手机 <600：近全宽错落叠放；
         * - 对话型窗口（搜索/设置/关于等）封顶宽高居中，工作窗
         *   （卷帘/五线谱/编辑器）吃满可用区；走带贴 Dock 上方
         *   居中，高 196dp 不小于其最小高 180dp。
         * 高度一律到 Dock 安全线为止，矮屏不被 Dock 遮挡。
         */
        fun defaultRect(
            kind: Win2Kind,
            landscape: Boolean,
            desktopWidthDp: Float = if (landscape) 1280f else 800f,
            desktopHeightDp: Float = if (landscape) 800f else 1100f,
        ): Win2Rect {
            val wDp = if (desktopWidthDp > 0f) desktopWidthDp else 1280f
            val hDp = if (desktopHeightDp > 0f) desktopHeightDp else 800f
            // 边距与吸附同源：平板 PageMargin 24（旧 18 与
            // snap 的 24 不一致，默认位松手会被吸走 6dp）；
            // 顶距同 margin，吸附贴顶目标同值不跳。
            val margin = if (wDp < ShellTokens.TabletMinWidthDp) {
                12f
            } else {
                ShellTokens.PageMargin.value
            }
            val top = if (wDp < ShellTokens.TabletMinWidthDp) {
                16f
            } else {
                margin
            }
            val bottomY = hDp - ShellTokens.WindowBottomInset.value
            val availH = (bottomY - top).coerceAtLeast(200f)
            val availW = (wDp - margin * 2f).coerceAtLeast(200f)
            fun rect(x: Float, y: Float, w: Float, h: Float) =
                Win2Rect(x / wDp, y / hDp, w / wDp, h / hDp)
            fun centered(widthDp: Float, heightDp: Float, stagger: Boolean = false): Win2Rect {
                val w = widthDp.coerceAtMost(availW)
                val h = heightDp.coerceAtMost(availH)
                val offset = if (stagger) (kind.ordinal % 3 - 1) * 8f else 0f
                val x = ((wDp - w) / 2f + offset)
                    .coerceIn(margin, (wDp - margin - w).coerceAtLeast(margin))
                return rect(x, top + (availH - h) / 2f, w, h)
            }

            if (kind == Win2Kind.TRANSPORT) {
                // 默认高 520：旧 196 扣标题栏只剩 147，封面卡
                // 190 就占满，播放/进度全在首屏外
                // 默认宽对齐双列阈值 700：旧 640 低于
                // PanelMetrics 双列线，走带恒单列
                val w = minOf(700f, availW)
                val h = minOf(520f, availH)
                return rect((wDp - w) / 2f, bottomY - h, w, h)
            }

            val tiled = (landscape && wDp >= ShellTokens.TabletLandscapeWidthDp) ||
                (!landscape && wDp >= 780f)
            if (tiled && kind in setOf(
                    Win2Kind.LIBRARY, Win2Kind.PROJECT,
                    Win2Kind.WORKSHOP, Win2Kind.MIXER,
                )
            ) {
                // 间隙与卡间档同源 16（旧 18 非 4 倍数）；
                // 左列可用宽 34% clamp 320-400，右列 cap
                // 880：桌面 1180 时左约 385、右约 731，
                // 过工坊双列阈值 700（旧左 470+右 cap 760
                // 时右列被左列挤到阈值下、平板分支死）。
                val gap = ShellTokens.Gap.value
                val leftW = (availW * 0.34f).coerceIn(320f, 400f)
                val rightW = (availW - gap - leftW).coerceAtMost(880f)
                val startX = (wDp - leftW - gap - rightW) / 2f
                return if (kind == Win2Kind.LIBRARY || kind == Win2Kind.PROJECT) {
                    rect(startX, top, leftW, availH)
                } else {
                    rect(startX + leftW + gap, top, rightW, availH)
                }
            }

            return when (kind) {
                Win2Kind.LIBRARY, Win2Kind.WORKSHOP,
                Win2Kind.PROJECT, Win2Kind.MIXER ->
                    centered(minOf(availW, 880f), availH, stagger = wDp < 840f)
                Win2Kind.ROLL, Win2Kind.SCORE, Win2Kind.EDITOR ->
                    centered(minOf(availW, if (landscape) 1240f else 920f), availH)
                Win2Kind.SEARCH -> centered(700f, minOf(availH, 820f))
                // 歌词行多吃高度：宽封顶 620、高尽量吃满可用区
                Win2Kind.LYRICS -> centered(620f, minOf(availH, 860f))
                // 中控/音色/设置默认宽对齐双列阈值 700
                // （旧 560/620 低于阈值，平板双栏分支死）
                Win2Kind.CONTROL, Win2Kind.SOUND ->
                    centered(700f, minOf(availH, 820f))
                Win2Kind.SETTINGS -> centered(700f, minOf(availH, 840f))
                Win2Kind.ABOUT, Win2Kind.LICENSE, Win2Kind.HELP ->
                    centered(480f, minOf(availH, 640f))
                Win2Kind.TRANSPORT -> centered(700f, 520f) // 上已处理，保 when 穷尽
            }
        }
    }
}
