package ci.kz.kotiya.midiplayer

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Typeface
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.lang.ref.WeakReference
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.min

/**
 * 五线谱渲染（选中轨）：按音域自动选高音/低音/大谱表，画调号、拍号、小节线、
 * 音符（时值分类+附点）、升降还原记号、加线、休止符、连音线（beam）、连音弧线，
 * 并支持整曲导出 PNG 长图与点击命中。
 *
 * 约定（集成方）：
 * - [ParsedMidi.keyFifths] 为调号升降数（-7..7，正=升号数，负=降号数，无元数据 0），
 *   [ParsedMidi.keyMinor] 表示小调（调号与关系大调相同，渲染只影响导出副标题文案；
 *   和声小调升高的导音会按调外音自动标临时记号）。
 * - draw 的背景由调用方填（本类只画谱面，背景透明）；正在响的音用强调色高亮。
 * - Paint/缓冲区为成员复用：draw/noteTimeAt 全程 synchronized；exportPng 只在
 *   逐行渲染时短暂持锁，PNG 压缩与落盘在锁外（调用方仍须在后台线程调用，
 *   压缩本身耗时）。导出写同目录临时文件后原子 rename，失败不毁旧导出。
 * - 拍号：分子 beatsPerBar / 分母 beatUnit 均为原曲真值（6/8 画
 *   6/8）。beatTimes 仍是四分音符网格，小节长度折合四分拍数
 *   beatsPerBar*4/beatUnit（6/8 = 3、3/2 = 6、3/8 = 1.5），
 *   小节线可落在四分拍之间（拍间插值定位）。
 * - 屏幕绘制为电脑 DAW 式多行系统分页：线距有绝对钳制（见 MAX_GAP），
 *   缩放同时改变线距与每行小节数/每页行数；单页音符数有硬上限抽稀，
 *   大曲只渲染当前页可见行，不整曲入缓冲。谱号/临时记号/休止符全部
 *   Canvas 手绘，不依赖字体音乐字形（缺字形曾出占位/巨字）。
 */
object ScoreRenderer {

    // 谱表模式
    private const val MODE_TREBLE = 0
    private const val MODE_BASS = 1
    private const val MODE_GRAND = 2

    // 临时记号类型
    private const val ACC_NONE = 0
    private const val ACC_SHARP = 1
    private const val ACC_FLAT = -1
    private const val ACC_NATURAL = 2

    // 时值分类下标：全 / 附点二分 / 二分 / 附点四分 / 四分 / 附点八分 / 八分 / 附点十六分 / 十六分
    private val CAT_BEATS = doubleArrayOf(4.0, 3.0, 2.0, 1.5, 1.0, 0.75, 0.5, 0.375, 0.25)
    private val CAT_HOLLOW = booleanArrayOf(true, true, true, false, false, false, false, false, false)
    private val CAT_TAILS = intArrayOf(0, 0, 0, 0, 0, 1, 1, 2, 2)
    private val CAT_DOTTED = booleanArrayOf(false, true, false, true, false, true, false, true, false)

    // 音名字母下标 C=0 D=1 E=2 F=3 G=4 A=5 B=6；自然音级在八度内的半音位置
    private val NATURAL_PC_TO_LETTER = intArrayOf(0, -1, 1, -1, 2, 3, -1, 4, -1, 5, -1, 6)
    // 各字母在升号顺序 F C G D A E B / 降号顺序 B E A D G C F 中的位置（0 起）
    private val SHARP_ORDER_POS = intArrayOf(1, 3, 5, 0, 2, 4, 6) // 按 C D E F G A B
    private val FLAT_ORDER_POS = intArrayOf(5, 3, 1, 6, 4, 2, 0)

    // 调号记号在谱面上的音级位置 d（d = 八度*7 + 字母下标；C4=28，中央 C）
    private val TREBLE_SHARP_D = intArrayOf(38, 35, 32, 36, 33, 37, 34) // F#5 C#5 G#4 D#5 A#4 E#5 B#4
    private val TREBLE_FLAT_D = intArrayOf(34, 37, 33, 36, 32, 35, 31)  // Bb4 Eb5 Ab4 Db5 Gb4 Cb5 Fb4
    private val BASS_SHARP_D = intArrayOf(24, 21, 25, 22, 19, 23, 20)   // F#3 C#3 G#3 D#3 A#2 E#3 B#2
    private val BASS_FLAT_D = intArrayOf(20, 23, 19, 22, 18, 21, 24)    // Bb2 Eb3 Ab2 Db3 Gb2 Cb3 Fb3

    private val DIGITS = arrayOf(
        "0", "1", "2", "3", "4", "5", "6", "7", "8", "9",
        "10", "11", "12", "13", "14", "15", "16",
    )
    private val MAJOR_NAMES = arrayOf(
        "Cb", "Gb", "Db", "Ab", "Eb", "Bb", "F", "C", "G", "D", "A", "E", "B", "F#", "C#",
    )
    private val MINOR_NAMES = arrayOf(
        "Ab", "Eb", "Bb", "F", "C", "G", "D", "A", "E", "B", "F#", "C#", "G#", "D#", "A#",
    )

    // ---- 复用 Paint / Path（draw 内不做大分配） ----
    private val fillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL }
    private val strokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
    }
    private val linePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.SQUARE
    }
    private val textPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { typeface = Typeface.SERIF }
    private val serifBold: Typeface = Typeface.create(Typeface.SERIF, Typeface.BOLD)
    private val path = Path()
    private val rectF = RectF()

    // 线距（px）绝对钳制：旧版 gap=areaHeight/14（单谱表 /8）无上限，
    // 高屏面板 gap 可达 ~100px，谱号字号 4.4*gap、音符头 1.28*gap 随之
    // 占满全屏。现 gap 只由宽度与缩放决定并钳制在此区间，
    // 高度只决定每页行数。MAX_GAP=30 时音符头宽 <=19.2px、拍号字 <=58.5px。
    private const val MIN_GAP = 7f
    private const val MAX_GAP = 30f
    // 单页绘制音符硬上限（性能预算）：超出按起音组抽稀（整组保留/丢弃，
    // 不拆和弦），单组再钳制 MAX_NOTES_PER_GROUP，缓冲容量随之有界，
    // 17481 音大曲整曲落入一页也不会溢出/逐音绘制。
    private const val MAX_DRAW_NOTES = 2600
    private const val MAX_NOTES_PER_GROUP = 16
    // 单行 collect 扫描封顶：窗口内音符再多也只等距抽样扫这么多，
    // 不让黑 MIDI 一页把每帧扫描拖到十万级（抽稀只影响谱面密度，
    // 与 MAX_DRAW_NOTES 同口径降级；正常曲目远低于此值不触发）。
    private const val MAX_COLLECT_SCAN = 16_384
    private const val MAX_ROWS_PER_PAGE = 6
    private const val MAX_BARS_PER_ROW = 8

    // 谱表模式缓存（单条目）：避免每帧全扫音域。弱引用持有，
    // 单例不强留最后一首曲子（切歌/关窗后可被 GC 回收）
    private var cachedParsed: WeakReference<ParsedMidi>? = null
    private var cachedChannel = Int.MIN_VALUE
    private var cachedMode = MODE_GRAND

    // 小节内临时记号状态：下标 d+16，值 0=未出现，否则 alter+2
    private val accState = IntArray(128)

    private class Layout {
        var mode = MODE_GRAND
        var gap = 10f // 五线谱线距
        var staffLeft = 0f
        var staffRight = 0f
        var clefX = 0f
        var keyX = 0f
        var keyCount = 0
        var timeX = 0f
        var musicLeft = 0f
        var musicRight = 0f
        var topY = 0f      // 第一行谱表顶线
        var bottomY = 0f   // 最后一行谱表底线
        var trebleTop = 0f
        var trebleBottom = 0f
        var bassTop = 0f
        var bassBottom = 0f
        var refD = 30      // y 换算基准音级
        var refY = 0f
    }

    private val layout = Layout()

    /** 一页多行系统的排布计划（draw 与 noteTimeAt 共用，保证命中一致）。 */
    private class PagePlan {
        var gap = 10f
        var rows = 1
        var barsPerRow = 1
        var rowPitch = 0f
        var pageStart = 0.0
        var rowDur = 0.0
    }

    private val pagePlan = PagePlan()

    /** 可见音符的平行数组缓冲（容量只增不减，draw/hit 共用）。 */
    private class Buf {
        var cap = 0
        var count = 0
        var idx = IntArray(0)       // 在 notesByChannel[channel] 中的下标
        var d = IntArray(0)         // 音级位置
        var acc = IntArray(0)
        var cat = IntArray(0)
        var tails = IntArray(0)
        var stemDir = IntArray(0)   // +1 干朝上，-1 朝下
        var staff = IntArray(0)     // 0 高音谱表，1 低音谱表
        var group = IntArray(0)     // 同起音组号
        var sub = IntArray(0)       // 组×谱表子组号 = group*2+staff
        var bar = IntArray(0)
        var beat = IntArray(0)
        var active = IntArray(0)
        var x = FloatArray(0)
        var y = FloatArray(0)
        var headDx = FloatArray(0)  // 二度音符头横向错开
        var accDx = FloatArray(0)   // 和弦内记号分列
        var stemEndY = FloatArray(0)
        var start = DoubleArray(0)
        var end = DoubleArray(0)
        var beatLen = DoubleArray(0)

        var groupCount = 0
        var gStart = DoubleArray(0)
        var gEnd = DoubleArray(0)
        var gBeatLen = DoubleArray(0)
        var gStaff = IntArray(0)

        // 子组（组×谱表）聚合，下标 sub
        var subCount = IntArray(0)
        var subMinY = FloatArray(0)
        var subMaxY = FloatArray(0)
        var subMinD = IntArray(0)
        var subMaxD = IntArray(0)
        var subTailsMin = IntArray(0)
        var subTailsMax = IntArray(0)
        var subStemDir = IntArray(0)
        var subStemX = FloatArray(0)
        var subBeamY = FloatArray(0)
        var subBeat = IntArray(0)
        var subBar = IntArray(0)
        var subActive = IntArray(0)
        var subHasStem = IntArray(0)
        var subStemEndY = FloatArray(0)
        var subBeamSeq = IntArray(0) // 0 未连梁，否则连梁序列号+1
        var subX = FloatArray(0)
        var subStart = DoubleArray(0)
        var subEnd = DoubleArray(0)
        var subBeatLen = DoubleArray(0)

        var seqCount = 0
        var seqFirstGroup = IntArray(0)
        var seqLastGroup = IntArray(0)
        var seqStaff = IntArray(0)
        var seqX0 = FloatArray(0)
        var seqX1 = FloatArray(0)
        var seqY0 = FloatArray(0)
        var seqY1 = FloatArray(0)
        var seqActive = IntArray(0)

        var scratch = IntArray(0)
        var scratchColD = IntArray(8)

        fun ensure(n: Int) {
            if (n > cap) {
                alloc(max(n, max(cap * 2, 64)))
            } else if (cap > 16384 && n < cap / 16) {
                // 大曲后缓冲只增不减会常驻数十个平行数组：
                // 需求骤降时缩回（阈值拉开防大小窗口交替时反复重分配）
                alloc(max(n * 2, 2048))
            }
        }

        /** 强制缩回小容量（releaseCache 用）。 */
        fun release() {
            if (cap > 64) alloc(64)
            count = 0
            groupCount = 0
            seqCount = 0
        }

        private fun alloc(newCap: Int) {
            cap = newCap
            idx = IntArray(newCap); d = IntArray(newCap); acc = IntArray(newCap)
            cat = IntArray(newCap); tails = IntArray(newCap); stemDir = IntArray(newCap)
            staff = IntArray(newCap); group = IntArray(newCap); sub = IntArray(newCap)
            bar = IntArray(newCap); beat = IntArray(newCap); active = IntArray(newCap)
            x = FloatArray(newCap); y = FloatArray(newCap); headDx = FloatArray(newCap)
            accDx = FloatArray(newCap); stemEndY = FloatArray(newCap)
            start = DoubleArray(newCap); end = DoubleArray(newCap); beatLen = DoubleArray(newCap)
            gStart = DoubleArray(newCap); gEnd = DoubleArray(newCap)
            gBeatLen = DoubleArray(newCap); gStaff = IntArray(newCap)
            val subCap = newCap * 2 + 4
            subCount = IntArray(subCap); subMinY = FloatArray(subCap); subMaxY = FloatArray(subCap)
            subMinD = IntArray(subCap); subMaxD = IntArray(subCap)
            subTailsMin = IntArray(subCap); subTailsMax = IntArray(subCap)
            subStemDir = IntArray(subCap); subStemX = FloatArray(subCap); subBeamY = FloatArray(subCap)
            subBeat = IntArray(subCap); subBar = IntArray(subCap); subActive = IntArray(subCap)
            subHasStem = IntArray(subCap); subStemEndY = FloatArray(subCap)
            subBeamSeq = IntArray(subCap); subX = FloatArray(subCap)
            subStart = DoubleArray(subCap); subEnd = DoubleArray(subCap); subBeatLen = DoubleArray(subCap)
            seqFirstGroup = IntArray(newCap); seqLastGroup = IntArray(newCap); seqStaff = IntArray(newCap)
            seqX0 = FloatArray(newCap); seqX1 = FloatArray(newCap)
            seqY0 = FloatArray(newCap); seqY1 = FloatArray(newCap); seqActive = IntArray(newCap)
            scratch = IntArray(newCap)
        }
    }

    private val buf = Buf()

    // 最近一次 collect 的输入是否按 start 升序（drawTies 扫描提前终止的前提）
    private var collectInputSorted = true

    // ================= 公开 API =================

    /**
     * 在 [canvas] 上画选中轨五线谱：电脑 DAW 式多行系统分页，[viewStart] 起
     * 一页（行数由高度/线距决定、每行小节数由宽度/线距决定），
     * [windowSeconds] 只作播放头锚点参考（调用方 viewStart=position-window/4）。
     * [scale] 缩放真生效：放大线距变大且每行小节数/每页行数变少，
     * 缩小反之。背景透明，由调用方填。
     */
    fun draw(
        canvas: Canvas,
        parsed: ParsedMidi,
        channel: Int,
        viewStart: Double,
        windowSeconds: Double,
        position: Double,
        areaWidth: Float,
        areaHeight: Float,
        dark: Boolean,
        scale: Float,
    ) {
        synchronized(this) {
            if (areaWidth <= 0f || areaHeight <= 0f || windowSeconds <= 0.0) return
            val plan = planPage(parsed, channel, areaWidth, areaHeight, scale, viewStart, windowSeconds)
            for (row in 0 until plan.rows) {
                drawSystem(
                    canvas, parsed, channel,
                    plan.pageStart + row * plan.rowDur, plan.rowDur, position,
                    areaWidth, plan.rowPitch, dark, scale,
                    showTimeSig = row == 0, finalBar = false,
                    includeEndNote = false, // 行界音只在下一行行首出现，不重复
                    topOffset = row * plan.rowPitch, forcedGap = plan.gap,
                )
            }
        }
    }

    /**
     * 点击命中：返回点中音符的 start 时间（容差内最近的音符头），无则 null。
     * 布局与 [draw] 共用同一套坐标函数，参数须与当前显示一致。
     */
    fun noteTimeAt(
        parsed: ParsedMidi,
        channel: Int,
        viewStart: Double,
        windowSeconds: Double,
        areaWidth: Float,
        areaHeight: Float,
        scale: Float,
        tapX: Float,
        tapY: Float,
    ): Double? {
        synchronized(this) {
            if (areaWidth <= 0f || areaHeight <= 0f || windowSeconds <= 0.0) return null
            val plan = planPage(parsed, channel, areaWidth, areaHeight, scale, viewStart, windowSeconds)
            val row = (tapY / plan.rowPitch).toInt().coerceIn(0, plan.rows - 1)
            val rowStart = plan.pageStart + row * plan.rowDur
            computeLayout(
                parsed, channel, areaWidth, plan.rowPitch, scale,
                showTimeSig = row == 0, topOffset = row * plan.rowPitch, forcedGap = plan.gap,
            )
            collect(
                parsed, channel, rowStart, rowStart + plan.rowDur,
                row * plan.rowPitch, (row + 1) * plan.rowPitch, Double.NEGATIVE_INFINITY,
            )
            val g = layout.gap
            // 谱号/调号/拍号区不命中（行首钳位的音不能隔区点中）
            if (tapX < layout.musicLeft - 0.7f * g) return null
            val rx = 1.35f * g
            val ry = 0.95f * g
            var best = -1
            var bestDist = 1.0f
            for (i in 0 until buf.count) {
                val dx = (tapX - (buf.x[i] + buf.headDx[i])) / rx
                val dy = (tapY - buf.y[i]) / ry
                val dist = dx * dx + dy * dy
                if (dist <= 1.0f && (best < 0 || dist < bestDist)) {
                    best = i
                    bestDist = dist
                }
            }
            return if (best >= 0) buf.start[best] else null
        }
    }

    /**
     * 导出整曲乐谱 PNG：多行系统（每行约 4 小节），白底黑谱，带标题/调号/拍号。
     * 长图高度钳制 + RGB_565 防 OOM，超长截断并在图上注明；位图分配仍 OOM 时
     * 逐次减半行数重试。写同目录临时文件、压缩成功后原子 rename 到目标：
     * 失败/被杀只留临时文件，旧导出不被截断毁掉。渲染逐行短暂持锁
     * （与 UI draw 交错），压缩与落盘全程锁外。须在后台线程调用。
     * 写文件失败抛 [IOException]。
     */
    fun exportPng(parsed: ParsedMidi, channel: Int, title: String, outFile: File) {
        if (outFile.isDirectory) {
            throw IOException("导出目标是目录: ${outFile.path}")
        }
        val bpb = max(1, parsed.beatsPerBar)
        val beatLen0 = beatLenAt(parsed, 0.0)
        val barDur0 = barQuarters(parsed) * beatLen0
        val beats = parsed.beatTimes
        // 小节起始时间表（纯读 parsed，锁外算；barStartAt 纯函数）
        val totalBars: Int = if (beats.isNotEmpty()) {
            max(1, ceil(beats.size / barQuarters(parsed)).toInt())
        } else {
            max(1, ceil(max(parsed.duration, 0.0) / barDur0).toInt())
        }
        val barStarts = DoubleArray(totalBars) { k -> barStartAt(parsed, k) }
        val endTime = max(parsed.duration, barStarts[totalBars - 1]) + beatLen0 * 0.5

        val mode = synchronized(this) { modeFor(parsed, channel) }
        val imgW = 1240
        val titleH = 150
        val footerH = 56
        val rowH = if (mode == MODE_GRAND) 320 else 248
        // 1240x8000 RGB_565 约 19.8MB（旧版 1240x10000 ARGB 约 49.6MB）；
        // 白底黑谱色阶简单，565 无可见损失
        val maxImgH = 8000
        val rowsTotal = max(1, (totalBars + 3) / 4)
        val maxRows = max(1, (maxImgH - titleH - footerH) / rowH)
        var rowsDrawn = min(rowsTotal, maxRows)
        var bitmap: Bitmap? = null
        while (bitmap == null) {
            try {
                bitmap = Bitmap.createBitmap(
                    imgW, titleH + rowsDrawn * rowH + footerH,
                    Bitmap.Config.RGB_565,
                )
            } catch (e: OutOfMemoryError) {
                if (rowsDrawn <= 1) {
                    throw IOException("内存不足，乐谱导出失败", e)
                }
                rowsDrawn = max(1, rowsDrawn / 2)
            }
        }
        val bmp = bitmap ?: throw IOException("内存不足，乐谱导出失败")
        val truncated = rowsDrawn < rowsTotal
        val barsDrawn = min(totalBars, rowsDrawn * 4)
        val imgH = bmp.height
        try {
            val canvas = Canvas(bmp)
            canvas.drawColor(Color.WHITE)

            // 标题 + 副标题（textPaint 为成员复用，持锁画）
            synchronized(this) {
                textPaint.typeface = serifBold
                textPaint.textAlign = Paint.Align.LEFT
                textPaint.color = Color.BLACK
                textPaint.textSize = 46f
                val titleText = ellipsize(title.ifBlank { "未命名" }, imgW - 96f)
                canvas.drawText(titleText, 48f, 72f, textPaint)
                textPaint.typeface = Typeface.SERIF
                textPaint.textSize = 27f
                textPaint.color = Color.rgb(90, 90, 90)
                val fifths = parsed.keyFifths.coerceIn(-7, 7)
                val keyName = if (parsed.keyMinor) {
                    MINOR_NAMES[fifths + 7] + " 小调"
                } else {
                    MAJOR_NAMES[fifths + 7] + " 大调"
                }
                val sub = "通道 ${channel + 1} · $bpb/${beatUnitOf(parsed)} 拍号" +
                    " · $keyName · 共 $totalBars 小节"
                canvas.drawText(ellipsize(sub, imgW - 96f), 48f, 118f, textPaint)
            }

            for (r in 0 until rowsDrawn) {
                val barFrom = r * 4
                val rowStart = barStarts[barFrom]
                val rowEnd = if (barFrom + 4 < totalBars) barStarts[barFrom + 4] else endTime
                val win = if (rowEnd > rowStart) rowEnd - rowStart else barDur0
                // 逐行持锁：行间释放，UI draw/noteTimeAt 不被整图导出堵死
                synchronized(this) {
                    canvas.save()
                    canvas.translate(24f, (titleH + r * rowH).toFloat())
                    drawSystem(
                        canvas, parsed, channel, rowStart, win, Double.NEGATIVE_INFINITY,
                        (imgW - 48).toFloat(), (rowH - 14).toFloat(),
                        dark = false, scale = 1f,
                        showTimeSig = r == 0,
                        finalBar = barFrom + 4 >= totalBars,
                        includeEndNote = false,
                    )
                    canvas.restore()
                }
            }

            // 页脚
            synchronized(this) {
                textPaint.typeface = Typeface.SERIF
                textPaint.textAlign = Paint.Align.LEFT
                textPaint.textSize = 26f
                textPaint.color = if (truncated) Color.rgb(178, 34, 34) else Color.rgb(120, 120, 120)
                val footer = if (truncated) {
                    "乐谱过长，仅导出前 $barsDrawn 小节（共 $totalBars 小节）"
                } else {
                    "共 $totalBars 小节"
                }
                canvas.drawText(footer, 48f, (imgH - 20).toFloat(), textPaint)
            }

            // 锁外压缩到同目录临时文件，成功后原子 rename；
            // 任一步失败都删临时文件、保留旧导出原样
            val parent = outFile.absoluteFile.parentFile
                ?: throw IOException("导出路径无父目录: ${outFile.path}")
            if (!parent.isDirectory && !parent.mkdirs() && !parent.isDirectory) {
                throw IOException("无法创建导出目录: ${parent.path}")
            }
            val tmp = File(parent, ".${outFile.name}.tmp-${System.nanoTime()}")
            var moved = false
            try {
                FileOutputStream(tmp).use { fos ->
                    val out = fos.buffered()
                    if (!bmp.compress(Bitmap.CompressFormat.PNG, 100, out)) {
                        throw IOException("PNG 编码失败: ${outFile.path}")
                    }
                    out.flush()
                    runCatching { fos.fd.sync() }
                }
                try {
                    Files.move(
                        tmp.toPath(), outFile.toPath(),
                        StandardCopyOption.ATOMIC_MOVE,
                        StandardCopyOption.REPLACE_EXISTING,
                    )
                } catch (e: IOException) {
                    // 原子 move 不支持/目标已存在等：临时文件还在就
                    // 回退普通 rename（同目录 POSIX rename 覆盖目标），
                    // 仍失败才抛错，旧导出始终未被动过
                    if (!tmp.exists() || !tmp.renameTo(outFile)) {
                        throw IOException("导出落盘失败: ${outFile.path}", e)
                    }
                }
                moved = true
            } finally {
                if (!moved) tmp.delete()
            }
        } finally {
            bmp.recycle()
        }
    }

    /** 释放单例缓存（谱表模式弱引用 + 大缓冲缩回），关曲/切歌时可调。 */
    fun releaseCache() {
        synchronized(this) {
            cachedParsed = null
            cachedChannel = Int.MIN_VALUE
            buf.release()
        }
    }

    // ================= 布局 =================

    /** 按选中轨实际音域选谱表：全在 C4 及以上只高音、全在 C4 以下只低音、跨域大谱表。 */
    private fun modeFor(parsed: ParsedMidi, channel: Int): Int {
        if (cachedParsed?.get() === parsed && cachedChannel == channel) return cachedMode
        val notes = parsed.notesByChannel[channel].orEmpty()
        var lo = Int.MAX_VALUE
        var hi = Int.MIN_VALUE
        for (n in notes) {
            if (n.pitch < lo) lo = n.pitch
            if (n.pitch > hi) hi = n.pitch
        }
        val mode = when {
            notes.isEmpty() -> MODE_GRAND
            lo >= 60 -> MODE_TREBLE
            hi < 60 -> MODE_BASS
            else -> MODE_GRAND
        }
        cachedParsed = WeakReference(parsed)
        cachedChannel = channel
        cachedMode = mode
        return mode
    }

    /** 系统纵向跨度（线距倍数）：谱表本体 + 上下加线/小节号余量。 */
    private fun systemSpanGaps(mode: Int): Float = if (mode == MODE_GRAND) 13.2f else 7.4f

    /**
     * 线距：只由宽度与缩放决定并绝对钳制 [MIN_GAP]..[MAX_GAP]，
     * 再受宽度（行首谱号/调号/拍号 + 最少乐音区须放得下）与单行高度约束。
     * 高度不再放大字形，只决定每页行数（见 [planPage]）。
     */
    private fun gapFor(areaWidth: Float, rowHeight: Float, scale: Float, mode: Int): Float {
        var gap = (areaWidth / 46f * scale.coerceIn(0.6f, 2.0f)).coerceIn(MIN_GAP, MAX_GAP)
        if (areaWidth > 0f) gap = min(gap, areaWidth / 26f)
        if (rowHeight > 0f) gap = min(gap, rowHeight / systemSpanGaps(mode))
        return max(gap, 3f)
    }

    /**
     * 一页排布：行数 = 高度 / 行高，每行小节数 = 乐音区宽 / 目标小节宽
     * （12.5 线距），两者都随缩放反向变化。页时长 = 行数*每行小节数*小节时长，
     * 可超过调用方窗口（缩小看更多）也可小于（放大只看当前几小节）；
     * 页起点锚定播放头：调用方 viewStart=position-window/4，页比窗口短时
     * 前移使播放头仍在页内约 1/4 处，页比窗口长时从 viewStart 起。
     */
    private fun planPage(
        parsed: ParsedMidi,
        channel: Int,
        areaWidth: Float,
        areaHeight: Float,
        scale: Float,
        viewStart: Double,
        windowSeconds: Double,
    ): PagePlan {
        val mode = modeFor(parsed, channel)
        val gap = gapFor(areaWidth, areaHeight, scale, mode)
        val rowPitch = systemSpanGaps(mode) * gap
        val rows = (areaHeight / rowPitch).toInt().coerceIn(1, MAX_ROWS_PER_PAGE)
        // 行首占用（谱号+调号+拍号+边距，线距倍数，与 computeLayout 一致）
        val keyCount = abs(parsed.keyFifths.coerceIn(-7, 7))
        val keyW = if (keyCount > 0) keyCount * 0.74f + 0.25f else 0.15f
        val headerGaps = 0.35f + 0.15f + 2.05f + keyW + 1.45f + 0.55f
        val musicW = max(areaWidth - headerGaps * gap, 4f * gap)
        val barsPerRow = (musicW / (12.5f * gap)).toInt().coerceIn(1, MAX_BARS_PER_ROW)
        val barDur = barQuarters(parsed) * beatLenAt(parsed, viewStart)
        val pageDur = rows * barsPerRow * barDur
        val pageStart = if (viewStart > 0.0 && pageDur < windowSeconds) {
            max(0.0, viewStart + windowSeconds * 0.25 - pageDur * 0.25)
        } else {
            max(0.0, viewStart)
        }
        // 曲末不画整页空系统：行数按剩余时长收紧（至少 1 行）
        val rowDur = barsPerRow * barDur
        val rowsUsed = if (parsed.duration > pageStart) {
            min(rows, max(1, ceil((parsed.duration - pageStart) / rowDur).toInt()))
        } else {
            1
        }
        pagePlan.gap = gap
        pagePlan.rows = rowsUsed
        pagePlan.barsPerRow = barsPerRow
        pagePlan.rowPitch = rowPitch
        pagePlan.pageStart = pageStart
        pagePlan.rowDur = rowDur
        return pagePlan
    }

    private fun computeLayout(
        parsed: ParsedMidi,
        channel: Int,
        areaWidth: Float,
        areaHeight: Float,
        scale: Float,
        showTimeSig: Boolean,
        topOffset: Float = 0f,
        forcedGap: Float? = null,
    ) {
        val mode = modeFor(parsed, channel)
        layout.mode = mode
        val gap = forcedGap ?: gapFor(areaWidth, areaHeight, scale, mode)
        layout.gap = gap

        val blockH = if (mode == MODE_GRAND) 10f * gap else 4f * gap
        val top = topOffset + (areaHeight - blockH) / 2f
        when (mode) {
            MODE_TREBLE -> {
                layout.trebleTop = top
                layout.trebleBottom = top + 4f * gap
                layout.bassTop = layout.trebleBottom
                layout.bassBottom = layout.trebleBottom
                layout.refD = 30 // E4 底线
                layout.refY = layout.trebleBottom
            }
            MODE_BASS -> {
                layout.bassTop = top
                layout.bassBottom = top + 4f * gap
                layout.trebleTop = layout.bassTop
                layout.trebleBottom = layout.bassTop
                layout.refD = 18 // G2 底线
                layout.refY = layout.bassBottom
            }
            else -> {
                layout.trebleTop = top
                layout.trebleBottom = top + 4f * gap
                layout.bassTop = layout.trebleBottom + 2f * gap
                layout.bassBottom = layout.bassTop + 4f * gap
                layout.refD = 30
                layout.refY = layout.trebleBottom
            }
        }
        layout.topY = top
        layout.bottomY = top + blockH

        layout.staffLeft = 0.35f * gap
        layout.staffRight = areaWidth - 0.35f * gap
        layout.clefX = layout.staffLeft + 0.15f * gap
        layout.keyCount = abs(parsed.keyFifths.coerceIn(-7, 7))
        layout.keyX = layout.clefX + 2.05f * gap
        val keyW = if (layout.keyCount > 0) layout.keyCount * 0.74f * gap + 0.25f * gap else 0.15f * gap
        layout.timeX = layout.keyX + keyW
        val timeW = if (showTimeSig) 1.45f * gap else 0.35f * gap
        layout.musicLeft = layout.timeX + timeW
        layout.musicRight = max(areaWidth - 0.55f * gap, layout.musicLeft + 2f * gap)
    }

    private fun yForD(d: Int): Float = layout.refY - (d - layout.refD) * layout.gap * 0.5f

    private fun xForTime(t: Double, viewStart: Double, windowSeconds: Double): Float {
        val frac = ((t - viewStart) / windowSeconds).toFloat()
        return layout.musicLeft + frac * (layout.musicRight - layout.musicLeft)
    }

    // ================= 音高拼写 / 调号 =================

    /** 某字母在当前调号下的升降：+1 升、-1 降、0 自然。 */
    private fun keyAlterForLetter(letter: Int, fifths: Int): Int = when {
        fifths > 0 && SHARP_ORDER_POS[letter] < fifths -> 1
        fifths < 0 && FLAT_ORDER_POS[letter] < -fifths -> -1
        else -> 0
    }

    /**
     * 把 MIDI 音高拼写成谱面音级+升降。黑键优先按调号拼写（调内音不标记号），
     * 调外音升号调按升号、降号调按降号拼写。返回打包值：d*4 + (alter+1)。
     * 简化：E#/Cb 等极端调的等音拼写不做（如 F# 大调的 65 记 F♮ 而非 E#）。
     */
    private fun spell(pitch: Int, fifths: Int): Int {
        val pc = ((pitch % 12) + 12) % 12
        val octave = Math.floorDiv(pitch, 12) - 1
        val naturalLetter = NATURAL_PC_TO_LETTER[pc]
        if (naturalLetter >= 0) {
            return (octave * 7 + naturalLetter) * 4 + 1 // alter 0
        }
        val sharpLetter = NATURAL_PC_TO_LETTER[pc - 1]
        val flatLetter = NATURAL_PC_TO_LETTER[pc + 1]
        val useSharp = when {
            keyAlterForLetter(sharpLetter, fifths) == 1 -> true
            keyAlterForLetter(flatLetter, fifths) == -1 -> false
            else -> fifths >= 0
        }
        return if (useSharp) {
            (octave * 7 + sharpLetter) * 4 + 2 // alter +1
        } else {
            (octave * 7 + flatLetter) * 4 + 0 // alter -1
        }
    }

    // ================= 时间 / 拍 =================

    /** 第一个 > time 的下标（二分）。 */
    private fun firstIndexAfter(list: List<Double>, time: Double): Int {
        var lo = 0
        var hi = list.size
        while (lo < hi) {
            val mid = (lo + hi) ushr 1
            if (list[mid] <= time) lo = mid + 1 else hi = mid
        }
        return lo
    }

    /** time 处一拍（四分音符）时长：优先 beatTimes 间距，SMPTE/无拍表时用 bpmAt。 */
    private fun beatLenAt(parsed: ParsedMidi, time: Double): Double {
        val beats = parsed.beatTimes
        if (beats.size >= 2) {
            var i = firstIndexAfter(beats, time) - 1
            if (i < 0) i = 0
            if (i >= beats.size - 1) i = beats.size - 2
            val len = beats[i + 1] - beats[i]
            if (len > 1e-6) return len
        }
        val bpm = parsed.bpmAt(time)
        return if (bpm > 1.0) 60.0 / bpm else 0.5
    }

    /** time 所在拍号（向下取整；略提前的音吸附到下一拍，便于连梁分组）。 */
    private fun beatIndexAt(parsed: ParsedMidi, time: Double, beatLen: Double): Int {
        val beats = parsed.beatTimes
        if (beats.isEmpty()) return Math.floor(time / beatLen).toInt()
        var i = firstIndexAfter(beats, time) - 1
        if (i + 1 < beats.size && beats[i + 1] - time < beatLen * 0.18) i += 1
        return i
    }

    /** 拍号分母消毒：解析器已校验 1..64 的 2 的幂，非法回退 4。 */
    private fun beatUnitOf(parsed: ParsedMidi): Int =
        parsed.beatUnit.takeIf { it in setOf(1, 2, 4, 8, 16, 32, 64) } ?: 4

    /**
     * 每小节折合四分拍数：6/8 = 3、3/2 = 6、3/8 = 1.5。
     * beatTimes 是四分网格，故小节线可落在四分拍之间。
     */
    private fun barQuarters(parsed: ParsedMidi): Double =
        max(1, parsed.beatsPerBar) * 4.0 / beatUnitOf(parsed)

    /**
     * 第 [bar] 小节起始时间（bar 从 0 起）：其四分拍位置在
     * beatTimes 间插值，超出拍表按末拍长外推；无拍表（SMPTE）
     * 按首拍长推算。
     */
    private fun barStartAt(parsed: ParsedMidi, bar: Int): Double {
        val q = bar * barQuarters(parsed)
        val beats = parsed.beatTimes
        if (beats.isEmpty()) return q * beatLenAt(parsed, 0.0)
        if (q <= 0.0) return beats[0] + q * beatLenAt(parsed, beats[0])
        val i = Math.floor(q).toInt()
        val frac = q - i
        return when {
            i >= beats.size - 1 -> beats[beats.size - 1] +
                (q - (beats.size - 1)) * beatLenAt(parsed, beats[beats.size - 1])
            frac <= 0.0 -> beats[i]
            else -> beats[i] + frac * (beats[i + 1] - beats[i])
        }
    }

    private fun barIndexAt(parsed: ParsedMidi, time: Double, beatLen: Double): Int {
        val barQ = barQuarters(parsed)
        val beats = parsed.beatTimes
        if (beats.isEmpty()) {
            return Math.floor(time / (beatLen * barQ) + 1e-9).toInt()
        }
        val i = firstIndexAfter(beats, time) - 1
        if (i < 0) return 0
        // time 的四分拍位置（拍间插值；表外按 beatLen 外推）
        val q = if (i + 1 < beats.size) {
            val span = beats[i + 1] - beats[i]
            i + if (span > 1e-9) (time - beats[i]) / span else 0.0
        } else {
            i + if (beatLen > 1e-9) (time - beats[i]) / beatLen else 0.0
        }
        return Math.floor(q / barQ + 1e-9).toInt()
    }

    private fun classify(beats: Double): Int {
        var best = CAT_BEATS.size - 1
        var bestErr = Double.MAX_VALUE
        val v = max(beats, 0.01)
        for (i in CAT_BEATS.indices) {
            val err = abs(ln(v / CAT_BEATS[i]))
            if (err < bestErr) {
                bestErr = err
                best = i
            }
        }
        return best
    }

    // ================= 收集可见音符并分组 =================

    /** time 所在小节的起始时间（临时记号预扫的起点）。 */
    private fun barStartTime(parsed: ParsedMidi, time: Double): Double =
        barStartAt(parsed, barIndexAt(parsed, time, beatLenAt(parsed, time)))

    private fun collect(
        parsed: ParsedMidi,
        channel: Int,
        viewStart: Double,
        viewEnd: Double,
        yTop: Float,
        yBottom: Float,
        position: Double,
        includeEnd: Boolean = true,
    ) {
        val windowSeconds = viewEnd - viewStart
        val notes = parsed.notesByChannel[channel].orEmpty()
        // 长音回看有界（窗前回扫封顶），更早的超长音走侧表补齐
        val range = parsed.channelNoteRangeInWindowBounded(
            channel, viewStart, viewEnd,
        )
        val longExtra = if (range.isEmpty()) {
            emptyList()
        } else {
            parsed.longNoteIndicesInChannelWindow(
                channel, viewStart, viewEnd, range.first,
            )
        }
        buf.count = 0
        buf.groupCount = 0
        buf.seqCount = 0
        collectInputSorted = true
        if (notes.isEmpty() || (range.isEmpty() && longExtra.isEmpty())) return

        // 临时记号预扫：窗口从小节中间开始时，同小节窗口外先出现的
        // 升/降/还原必须计入状态，否则窗口内同音级漏标/多标读错音高。
        // 扫描起点扩到本小节头（上限 1024 个音，防极端密集小节拖慢每帧），
        // 预扫音只更新记号状态、不入 buf（与可见音同一趟按 start 顺序处理，
        // 长音与短音交错时顺序才对）。
        var scanFirst = range.first
        val barStart = barStartTime(parsed, viewStart)
        if (barStart < viewStart - 1e-9) {
            var lo = 0
            var hi = notes.size
            while (lo < hi) {
                val mid = (lo + hi) ushr 1
                if (notes[mid].start < barStart - 1e-9) lo = mid + 1 else hi = mid
            }
            if (lo < scanFirst) scanFirst = lo
            if (range.first - scanFirst > 1024) {
                scanFirst = range.first - 1024
            }
        }

        // 排序校验：分组/记号/连梁都假设 start 升序（解析器契约）。
        // 乱序时按 start 重排本趟扫描下标，不让错误静默扩散；
        // 注：range 的二分选取本身仍依赖该契约，乱序输入可能漏选窗口外音。
        var sorted = true
        // 排序校验本身也封顶：超大窗口信任解析器契约（start 升序），
        // 不为校验再全窗扫一遍；小窗口保持原校验+重排兜底。
        val sortedCheckLast = if (range.isEmpty()) {
            scanFirst - 1
        } else {
            min(range.last, scanFirst + MAX_COLLECT_SCAN)
        }
        for (i in scanFirst + 1..sortedCheckLast) {
            if (notes[i].start < notes[i - 1].start - 1e-9) {
                sorted = false
                break
            }
        }
        collectInputSorted = sorted
        val order: IntArray? = if (sorted || range.isEmpty()) {
            null
        } else {
            (scanFirst..range.last)
                .sortedWith(compareBy({ notes[it].start }, { notes[it].pitch }))
                .toIntArray()
        }
        // 抽稀步长：窗口音数超单页预算时按起音组整组抽稀（见 MAX_DRAW_NOTES），
        // 缓冲只按预算分配，不随整曲音数膨胀
        val windowCount = if (range.isEmpty()) {
            longExtra.size
        } else {
            range.last - range.first + 1 + longExtra.size
        }
        val thinStride = max(1, (windowCount + MAX_DRAW_NOTES - 1) / MAX_DRAW_NOTES)
        buf.ensure(min(windowCount, MAX_DRAW_NOTES + MAX_NOTES_PER_GROUP))

        val fifths = parsed.keyFifths.coerceIn(-7, 7)
        val g = layout.gap
        accState.fill(0)
        var lastBar = Int.MIN_VALUE
        var m = 0
        var groupOrdinal = -1
        var groupStartTime = Double.NEGATIVE_INFINITY
        var keptInGroup = 0
        val scanCount = if (range.isEmpty()) 0 else range.last - scanFirst + 1
        // 扫描封顶：超限等距抽样（覆盖全窗不截尾）；超长音侧表
        // 全量先行（起音更早，记号状态顺序才对，数量通常极小）。
        val scanStride = if (scanCount > MAX_COLLECT_SCAN) {
            (scanCount + MAX_COLLECT_SCAN - 1) / MAX_COLLECT_SCAN
        } else {
            1
        }
        var extraPos = 0
        var mainPos = 0
        while (extraPos < longExtra.size || mainPos < scanCount) {
            val i = if (extraPos < longExtra.size) {
                longExtra[extraPos++]
            } else {
                val idx = order?.get(mainPos) ?: (scanFirst + mainPos)
                mainPos += scanStride
                idx
            }
            val note = notes[i]
            if (note.start > viewEnd) continue
            if (!includeEnd && note.start >= viewEnd - 1e-9) continue
            val packed = spell(note.pitch, fifths)
            val d = Math.floorDiv(packed, 4)
            val alter = packed - d * 4 - 1
            val beatLen = beatLenAt(parsed, note.start)
            val bar = barIndexAt(parsed, note.start, beatLen)
            if (bar != lastBar) {
                accState.fill(0)
                lastBar = bar
            }
            // 临时记号：与调号/同小节内上一次同音级状态不同才标（♯/♭/♮）。
            // 状态更新先于可见性过滤：窗口外/纵坐标越界的音同样改变
            // 本小节记号状态，跳过会让后续同音级标错。
            val letter = ((d % 7) + 7) % 7
            val stateIdx = d + 16
            val prevAlter = if (stateIdx in accState.indices && accState[stateIdx] != 0) {
                accState[stateIdx] - 2
            } else {
                keyAlterForLetter(letter, fifths)
            }
            var acc = ACC_NONE
            if (alter != prevAlter) {
                acc = when (alter) {
                    1 -> ACC_SHARP
                    -1 -> ACC_FLAT
                    else -> ACC_NATURAL
                }
                if (stateIdx in accState.indices) accState[stateIdx] = alter + 2
            }
            // 以下才是可见性过滤（预扫音在此被挡下，只留记号状态）
            if (note.end < viewStart - 1e-9) continue
            val y = yForD(d)
            if (y < yTop - 2.2f * g || y > yBottom + 2.2f * g) continue
            // 抽稀：同起音组整组保留/丢弃（不拆和弦），单组钳制音数；
            // 记号状态已在上方更新，抽稀不影响后续音的升降判定
            if (note.start - groupStartTime > 0.015) {
                groupOrdinal++
                groupStartTime = note.start
                keptInGroup = 0
            }
            if (groupOrdinal % thinStride != 0) continue
            if (keptInGroup >= MAX_NOTES_PER_GROUP) continue
            keptInGroup++
            val cat = classify((note.end - note.start) / beatLen)
            buf.idx[m] = i
            buf.d[m] = d
            buf.acc[m] = acc
            buf.cat[m] = cat
            buf.tails[m] = CAT_TAILS[cat]
            buf.staff[m] = when (layout.mode) {
                MODE_TREBLE -> 0
                MODE_BASS -> 1
                else -> if (note.pitch >= 60) 0 else 1
            }
            buf.bar[m] = bar
            buf.beat[m] = beatIndexAt(parsed, note.start, beatLen)
            buf.active[m] = if (position >= note.start && position < note.end) 1 else 0
            buf.x[m] = if (note.start <= viewStart) {
                layout.musicLeft
            } else {
                min(xForTime(note.start, viewStart, windowSeconds), layout.musicRight)
            }
            buf.y[m] = y
            buf.headDx[m] = 0f
            buf.accDx[m] = 0f
            buf.start[m] = note.start
            buf.end[m] = note.end
            buf.beatLen[m] = beatLen
            m++
        }
        buf.count = m
        if (m == 0) return
        groupPass()
        beamPass()
        offsetPass()
    }

    /** 同起音分组 + 子组（组×谱表）聚合 + 初始符干方向。 */
    private fun groupPass() {
        val g = layout.gap
        var groupId = -1
        var groupStart = Double.NEGATIVE_INFINITY
        for (i in 0 until buf.count) {
            if (buf.start[i] - groupStart > 0.015) {
                groupId++
                groupStart = buf.start[i]
                buf.gStart[groupId] = buf.start[i]
                buf.gEnd[groupId] = buf.end[i]
                buf.gBeatLen[groupId] = buf.beatLen[i]
                buf.gStaff[groupId] = buf.staff[i]
                // 初始化该组两个子组
                for (s in 0..1) {
                    val sub = groupId * 2 + s
                    buf.subCount[sub] = 0
                    buf.subMinY[sub] = Float.MAX_VALUE
                    buf.subMaxY[sub] = -Float.MAX_VALUE
                    buf.subMinD[sub] = Int.MAX_VALUE
                    buf.subMaxD[sub] = Int.MIN_VALUE
                    buf.subTailsMin[sub] = Int.MAX_VALUE
                    buf.subTailsMax[sub] = 0
                    buf.subActive[sub] = 0
                    buf.subHasStem[sub] = 0
                    buf.subBeamSeq[sub] = 0
                    buf.subX[sub] = buf.x[i]
                    buf.subStart[sub] = buf.start[i]
                    buf.subEnd[sub] = buf.end[i]
                    buf.subBeatLen[sub] = buf.beatLen[i]
                    buf.subBeat[sub] = buf.beat[i]
                    buf.subBar[sub] = buf.bar[i]
                }
            }
            buf.group[i] = groupId
            val sub = groupId * 2 + buf.staff[i]
            buf.sub[i] = sub
            if (buf.end[i] > buf.gEnd[groupId]) buf.gEnd[groupId] = buf.end[i]
            buf.subCount[sub]++
            if (buf.y[i] < buf.subMinY[sub]) buf.subMinY[sub] = buf.y[i]
            if (buf.y[i] > buf.subMaxY[sub]) buf.subMaxY[sub] = buf.y[i]
            if (buf.d[i] < buf.subMinD[sub]) buf.subMinD[sub] = buf.d[i]
            if (buf.d[i] > buf.subMaxD[sub]) buf.subMaxD[sub] = buf.d[i]
            if (buf.tails[i] < buf.subTailsMin[sub]) buf.subTailsMin[sub] = buf.tails[i]
            if (buf.tails[i] > buf.subTailsMax[sub]) buf.subTailsMax[sub] = buf.tails[i]
            if (buf.end[i] > buf.subEnd[sub]) buf.subEnd[sub] = buf.end[i]
            if (buf.active[i] == 1) buf.subActive[sub] = 1
            if (buf.cat[i] != 0) buf.subHasStem[sub] = 1
        }
        buf.groupCount = groupId + 1

        // 符干方向：离中线最远的音决定（高音谱表中线 B4 d=34，低音谱表中线 D3 d=22）
        for (grp in 0 until buf.groupCount) {
            for (s in 0..1) {
                val sub = grp * 2 + s
                if (buf.subCount[sub] == 0) continue
                val middleD = if (s == 0) 34 else 22
                val dir = if (buf.subMaxD[sub] - middleD >= middleD - buf.subMinD[sub]) -1 else 1
                buf.subStemDir[sub] = dir
                buf.subStemX[sub] = buf.subX[sub] + if (dir > 0) 0.58f * g else -0.58f * g
            }
        }
        for (i in 0 until buf.count) {
            buf.stemDir[i] = buf.subStemDir[buf.sub[i]]
        }
    }

    /**
     * 连梁：同谱表、同拍（beat 相同）、连续的八分/十六分子组连成一梁替代符尾。
     * 附点八分+十六分同拍自然成组；跨拍/有休止间隔则断开。
     */
    private fun beamPass() {
        val g = layout.gap
        buf.seqCount = 0
        for (staff in 0..1) {
            var seqFirst = -1
            var prevGrp = -1
            fun closeSeq(lastGrp: Int) {
                if (seqFirst < 0) return
                if (lastGrp > seqFirst) {
                    // 统一符干方向：全序列离中线最远音决定
                    val middleD = if (staff == 0) 34 else 22
                    var minD = Int.MAX_VALUE
                    var maxD = Int.MIN_VALUE
                    var anyActive = 0
                    for (grp in seqFirst..lastGrp) {
                        val sub = grp * 2 + staff
                        if (buf.subMinD[sub] < minD) minD = buf.subMinD[sub]
                        if (buf.subMaxD[sub] > maxD) maxD = buf.subMaxD[sub]
                        if (buf.subActive[sub] == 1) anyActive = 1
                    }
                    val dir = if (maxD - middleD >= middleD - minD) -1 else 1
                    val seq = buf.seqCount++
                    buf.seqFirstGroup[seq] = seqFirst
                    buf.seqLastGroup[seq] = lastGrp
                    buf.seqStaff[seq] = staff
                    buf.seqActive[seq] = anyActive
                    // 梁的纵坐标：保证每根符干至少 2.4 个线距，斜率钳制
                    var beamY: Float
                    if (dir > 0) {
                        var minY = Float.MAX_VALUE
                        for (grp in seqFirst..lastGrp) {
                            val sub = grp * 2 + staff
                            if (buf.subMinY[sub] < minY) minY = buf.subMinY[sub]
                        }
                        beamY = minY - 3.3f * g
                    } else {
                        var maxY = -Float.MAX_VALUE
                        for (grp in seqFirst..lastGrp) {
                            val sub = grp * 2 + staff
                            if (buf.subMaxY[sub] > maxY) maxY = buf.subMaxY[sub]
                        }
                        beamY = maxY + 3.3f * g
                    }
                    val firstSub = seqFirst * 2 + staff
                    val lastSub = lastGrp * 2 + staff
                    val slope = ((buf.subMaxY[lastSub] + buf.subMinY[lastSub]) -
                        (buf.subMaxY[firstSub] + buf.subMinY[firstSub])) * 0.5f
                    // 梁的倾斜方向随音高走向，与符干方向无关
                    val dy = (slope * 0.3f).coerceIn(-0.7f * g, 0.7f * g)
                    // 斜梁不得让任何符干短于 2.2 个线距：整体平移梁
                    for (grp in seqFirst..lastGrp) {
                        val sub = grp * 2 + staff
                        val t = if (lastGrp == seqFirst) 0f else (grp - seqFirst).toFloat() / (lastGrp - seqFirst)
                        val yAt = beamY + dy * t
                        if (dir > 0) {
                            val need = buf.subMinY[sub] - 2.2f * g
                            if (yAt > need) beamY -= (yAt - need)
                        } else {
                            val need = buf.subMaxY[sub] + 2.2f * g
                            if (yAt < need) beamY += (need - yAt)
                        }
                    }
                    for (grp in seqFirst..lastGrp) {
                        val sub = grp * 2 + staff
                        val t = (grp - seqFirst).toFloat() / (lastGrp - seqFirst)
                        buf.subStemDir[sub] = dir
                        buf.subStemX[sub] = buf.subX[sub] + if (dir > 0) 0.58f * g else -0.58f * g
                        buf.subBeamY[sub] = beamY + dy * t
                        buf.subBeamSeq[sub] = seq + 1
                    }
                    buf.seqX0[seq] = buf.subStemX[firstSub]
                    buf.seqX1[seq] = buf.subStemX[lastSub]
                    buf.seqY0[seq] = buf.subBeamY[firstSub]
                    buf.seqY1[seq] = buf.subBeamY[lastSub]
                }
                seqFirst = -1
                prevGrp = -1
            }
            for (grp in 0 until buf.groupCount) {
                val sub = grp * 2 + staff
                val eligible = buf.subCount[sub] > 0 && buf.subTailsMin[sub] >= 1
                if (!eligible) {
                    closeSeq(prevGrp)
                    continue
                }
                if (seqFirst < 0) {
                    seqFirst = grp
                } else {
                    val prevSub = prevGrp * 2 + staff
                    val sameBeat = buf.subBeat[sub] == buf.subBeat[prevSub] &&
                        buf.subBar[sub] == buf.subBar[prevSub]
                    val gapOk = buf.subStart[sub] - buf.subStart[prevSub] <= buf.subBeatLen[prevSub] * 1.05 &&
                        buf.subStart[sub] - buf.subEnd[prevSub] <= buf.subBeatLen[prevSub] * 0.35
                    if (!sameBeat || !gapOk) {
                        closeSeq(prevGrp)
                        seqFirst = grp
                    }
                }
                prevGrp = grp
            }
            closeSeq(prevGrp)
        }
        for (grp in 0 until buf.groupCount) {
            for (staff in 0..1) {
                val sub = grp * 2 + staff
                if (buf.subCount[sub] == 0) continue
                buf.subStemEndY[sub] = when {
                    buf.subBeamSeq[sub] != 0 -> buf.subBeamY[sub]
                    buf.subStemDir[sub] > 0 -> buf.subMinY[sub] - 3.5f * g
                    else -> buf.subMaxY[sub] + 3.5f * g
                }
            }
        }
        // 回填每音符的符干方向与干端 Y
        for (i in 0 until buf.count) {
            val sub = buf.sub[i]
            buf.stemDir[i] = buf.subStemDir[sub]
            buf.stemEndY[i] = when {
                buf.subBeamSeq[sub] != 0 -> buf.subBeamY[sub]
                buf.stemDir[i] > 0 -> buf.subMinY[sub] - 3.5f * g
                else -> buf.subMaxY[sub] + 3.5f * g
            }
        }
    }

    /** 和弦内二度音符头错开、临时记号分列。 */
    private fun offsetPass() {
        val g = layout.gap
        var i = 0
        while (i < buf.count) {
            var j = i + 1
            while (j < buf.count && buf.group[j] == buf.group[i]) j++
            for (staff in 0..1) {
                // 收集本子组音符下标，按音级升序插入排序（和弦通常很小）
                var n = 0
                for (k in i until j) {
                    if (buf.staff[k] == staff) buf.scratch[n++] = k
                }
                for (a in 1 until n) {
                    val v = buf.scratch[a]
                    var b = a - 1
                    while (b >= 0 && buf.d[buf.scratch[b]] > buf.d[v]) {
                        buf.scratch[b + 1] = buf.scratch[b]
                        b--
                    }
                    buf.scratch[b + 1] = v
                }
                // 二度/同度：相邻音级差 <=1 时把后一个头错到符干另一侧（交替）
                var prevD = Int.MIN_VALUE
                var prevOffset = false
                for (a in 0 until n) {
                    val k = buf.scratch[a]
                    val close = prevD != Int.MIN_VALUE && buf.d[k] - prevD <= 1
                    if (close && !prevOffset) {
                        buf.headDx[k] = if (buf.stemDir[k] > 0) 1.18f * g else -1.18f * g
                        prevOffset = true
                    } else {
                        prevOffset = false
                    }
                    prevD = buf.d[k]
                }
                // 记号分列：自上而下贪心，音级差 <4 的记号不同列
                buf.scratchColD.fill(Int.MIN_VALUE / 2)
                for (a in n - 1 downTo 0) {
                    val k = buf.scratch[a]
                    if (buf.acc[k] == ACC_NONE) continue
                    var col = 0
                    while (col < buf.scratchColD.size &&
                        abs(buf.d[k] - buf.scratchColD[col]) < 4
                    ) col++
                    if (col >= buf.scratchColD.size) col = buf.scratchColD.size - 1
                    buf.scratchColD[col] = buf.d[k]
                    buf.accDx[k] = -col * 0.8f * g
                }
            }
            i = j
        }
    }

    // ================= 绘制 =================

    /** 画一行系统（[topOffset] 为该行在画布上的纵向起点，导出时为 0）。 */
    private fun drawSystem(
        canvas: Canvas,
        parsed: ParsedMidi,
        channel: Int,
        viewStart: Double,
        windowSeconds: Double,
        position: Double,
        areaWidth: Float,
        areaHeight: Float,
        dark: Boolean,
        scale: Float,
        showTimeSig: Boolean,
        finalBar: Boolean,
        includeEndNote: Boolean = true,
        topOffset: Float = 0f,
        forcedGap: Float? = null,
    ) {
        if (areaWidth <= 0f || areaHeight <= 0f || windowSeconds <= 0.0) return
        computeLayout(parsed, channel, areaWidth, areaHeight, scale, showTimeSig, topOffset, forcedGap)
        val viewEnd = viewStart + windowSeconds
        collect(
            parsed, channel, viewStart, viewEnd,
            topOffset, topOffset + areaHeight, position, includeEndNote,
        )

        val g = layout.gap
        // 暖墨谱面 + 陶土橙当前音（原蓝/绿与暖色主题割裂）
        val noteColor = if (dark) Color.rgb(245, 240, 233) else Color.rgb(45, 37, 32)
        val staffColor = if (dark) Color.argb(179, 190, 178, 166) else Color.argb(200, 110, 98, 88)
        val dimColor = if (dark) Color.rgb(190, 178, 166) else Color.rgb(110, 98, 88)
        val accentColor = if (dark) Color.rgb(217, 119, 87) else Color.rgb(180, 74, 36)

        drawStaffLines(canvas, staffColor)
        drawBarLines(canvas, parsed, viewStart, windowSeconds, staffColor, dimColor, finalBar)
        drawClefsAndKey(canvas, parsed, noteColor, showTimeSig)

        // 播放头
        if (position >= viewStart && position < viewEnd) {
            val px = xForTime(position, viewStart, windowSeconds)
            linePaint.color = accentColor
            linePaint.alpha = 140
            linePaint.strokeWidth = max(1.5f, 0.16f * g)
            canvas.drawLine(px, layout.topY - 0.8f * g, px, layout.bottomY + 0.8f * g, linePaint)
            linePaint.alpha = 255
        }

        drawRests(canvas, parsed, viewStart, viewEnd, windowSeconds, noteColor)
        drawTies(canvas, parsed, channel, viewStart, viewEnd, windowSeconds, noteColor, accentColor)
        drawStemsAndFlags(canvas, noteColor, accentColor)
        drawBeams(canvas, noteColor, accentColor)
        drawHeads(canvas, noteColor, accentColor)
    }

    private fun drawStaffLines(canvas: Canvas, staffColor: Int) {
        val g = layout.gap
        linePaint.color = staffColor
        linePaint.strokeWidth = max(1f, 0.11f * g)
        fun staff(top: Float) {
            for (i in 0..4) {
                val y = top + i * g
                canvas.drawLine(layout.staffLeft, y, layout.staffRight, y, linePaint)
            }
        }
        if (layout.mode != MODE_BASS) staff(layout.trebleTop)
        if (layout.mode != MODE_TREBLE) staff(layout.bassTop)
        // 左端连接线
        linePaint.strokeWidth = max(1.2f, 0.16f * g)
        canvas.drawLine(layout.staffLeft, layout.topY, layout.staffLeft, layout.bottomY, linePaint)
    }

    private fun drawBarLines(
        canvas: Canvas,
        parsed: ParsedMidi,
        viewStart: Double,
        windowSeconds: Double,
        staffColor: Int,
        dimColor: Int,
        finalBar: Boolean,
    ) {
        val g = layout.gap
        val viewEnd = viewStart + windowSeconds
        // 小节间距估算：太密时小节号隔几个画一个
        val barDur = barQuarters(parsed) * beatLenAt(parsed, viewStart)
        val barSpacingPx = (layout.musicRight - layout.musicLeft) * (barDur / windowSeconds).toFloat()
        val numberStep = if (barSpacingPx > 0f) {
            max(1, ceil(2.8f * g / barSpacingPx).toInt())
        } else {
            1
        }

        linePaint.color = staffColor
        linePaint.strokeWidth = max(1f, 0.13f * g)
        textPaint.typeface = Typeface.SERIF
        textPaint.textAlign = Paint.Align.LEFT
        textPaint.textSize = max(9f, 1.02f * g)
        textPaint.color = dimColor

        fun barLine(barIndex: Int, t: Double) {
            val x = xForTime(t, viewStart, windowSeconds)
            if (x < layout.musicLeft - 1f || x > layout.musicRight + 1f) return
            if (x > layout.musicLeft + 1f) {
                canvas.drawLine(x, layout.topY, x, layout.bottomY, linePaint)
            }
            if (barIndex % numberStep == 0) {
                canvas.drawText(
                    (barIndex + 1).toString(),
                    x + 0.18f * g,
                    layout.topY - 0.55f * g,
                    textPaint,
                )
            }
        }

        // 从窗首所在小节起逐条画（恰在窗首时也要画小节号）；
        // 小节线位置由 barStartAt 按真拍号插值，guard 防极端拍号死循环
        var bar = barIndexAt(parsed, viewStart, beatLenAt(parsed, viewStart))
        if (bar < 0) bar = 0
        var guard = 0
        while (guard++ < 200_000) {
            val t = barStartAt(parsed, bar)
            if (t > viewEnd + 1e-6) break
            if (t >= viewStart - 1e-6) barLine(bar, t)
            bar++
        }

        if (finalBar) {
            val x = layout.musicRight
            linePaint.strokeWidth = max(1f, 0.13f * g)
            canvas.drawLine(x - 0.55f * g, layout.topY, x - 0.55f * g, layout.bottomY, linePaint)
            fillPaint.color = staffColor
            canvas.drawRect(x - 0.38f * g, layout.topY, x - 0.05f * g, layout.bottomY, fillPaint)
        }
    }

    private fun drawClefsAndKey(
        canvas: Canvas,
        parsed: ParsedMidi,
        noteColor: Int,
        showTimeSig: Boolean,
    ) {
        val g = layout.gap
        val fifths = parsed.keyFifths.coerceIn(-7, 7)
        if (layout.mode != MODE_BASS) {
            drawClef(canvas, treble = true, top = layout.trebleTop, bottom = layout.trebleBottom, color = noteColor)
            drawKeySig(canvas, fifths, treble = true, color = noteColor)
            if (showTimeSig) drawTimeSig(canvas, parsed.beatsPerBar, beatUnitOf(parsed), layout.trebleTop, noteColor)
        }
        if (layout.mode != MODE_TREBLE) {
            drawClef(canvas, treble = false, top = layout.bassTop, bottom = layout.bassBottom, color = noteColor)
            drawKeySig(canvas, fifths, treble = false, color = noteColor)
            if (showTimeSig) drawTimeSig(canvas, parsed.beatsPerBar, beatUnitOf(parsed), layout.bassTop, noteColor)
        }
    }

    /**
     * 谱号全部 Canvas 手绘：字体音乐字形（𝄞/𝄢）在多数安卓字体缺失，
     * hasGlyph 误报/回退字母都曾出巨字占位，手绘尺寸只随线距 g 缩放。
     */
    private fun drawClef(canvas: Canvas, treble: Boolean, top: Float, bottom: Float, color: Int) {
        val g = layout.gap
        val cx = layout.clefX + 0.85f * g
        strokePaint.color = color
        strokePaint.strokeWidth = max(1.4f, 0.19f * g)
        if (treble) {
            val gLineY = bottom - g // G 线（下数第二线），螺旋中心
            // 主笔画：自谱表上方下行，穿过螺旋，尾部在谱表下方回钩
            path.reset()
            path.moveTo(cx + 0.32f * g, top - 0.62f * g)
            path.cubicTo(
                cx - 0.42f * g, top + 0.5f * g,
                cx - 0.58f * g, bottom - 0.35f * g,
                cx - 0.12f * g, bottom + 0.72f * g,
            )
            path.cubicTo(
                cx + 0.18f * g, bottom + 1.28f * g,
                cx - 0.52f * g, bottom + 1.42f * g,
                cx - 0.55f * g, bottom + 0.95f * g,
            )
            canvas.drawPath(path, strokePaint)
            // 螺旋：绕 G 线一圈
            path.reset()
            path.arcTo(
                RectF(cx - 0.62f * g, gLineY - 0.62f * g, cx + 0.62f * g, gLineY + 0.62f * g),
                90f, 330f,
            )
            canvas.drawPath(path, strokePaint)
            // 上行内笔画连接螺旋与顶端
            path.reset()
            path.moveTo(cx + 0.32f * g, top - 0.62f * g)
            path.cubicTo(
                cx + 0.55f * g, top + 0.9f * g,
                cx + 0.42f * g, gLineY - 0.4f * g,
                cx, gLineY,
            )
            canvas.drawPath(path, strokePaint)
            fillPaint.color = color
            canvas.drawCircle(cx, gLineY, max(1.2f, 0.13f * g), fillPaint)
        } else {
            val fLineY = top + g // F 线（上数第二线），两点夹之
            // 弧线：自 F 线上方起，向右隆起后收回
            path.reset()
            path.moveTo(layout.clefX + 0.22f * g, top + 0.28f * g)
            path.cubicTo(
                layout.clefX + 1.05f * g, top + 0.18f * g,
                layout.clefX + 1.42f * g, top + 0.95f * g,
                layout.clefX + 1.05f * g, top + 1.72f * g,
            )
            path.cubicTo(
                layout.clefX + 0.8f * g, top + 2.18f * g,
                layout.clefX + 0.35f * g, top + 2.25f * g,
                layout.clefX + 0.22f * g, top + 2.05f * g,
            )
            canvas.drawPath(path, strokePaint)
            fillPaint.color = color
            canvas.drawCircle(layout.clefX + 0.28f * g, top + 0.32f * g, max(1.6f, 0.21f * g), fillPaint)
            canvas.drawCircle(layout.clefX + 1.68f * g, fLineY - 0.48f * g, max(1.3f, 0.15f * g), fillPaint)
            canvas.drawCircle(layout.clefX + 1.68f * g, fLineY + 0.48f * g, max(1.3f, 0.15f * g), fillPaint)
        }
    }

    private fun drawKeySig(canvas: Canvas, fifths: Int, treble: Boolean, color: Int) {
        val count = abs(fifths)
        if (count == 0) return
        val g = layout.gap
        val table = when {
            treble && fifths > 0 -> TREBLE_SHARP_D
            treble -> TREBLE_FLAT_D
            fifths > 0 -> BASS_SHARP_D
            else -> BASS_FLAT_D
        }
        val type = if (fifths > 0) ACC_SHARP else ACC_FLAT
        for (i in 0 until count) {
            val cx = layout.keyX + (i * 0.74f + 0.34f) * g
            drawAccidental(canvas, cx, yForD(table[i]), type, color)
        }
    }

    private fun drawTimeSig(
        canvas: Canvas,
        beatsPerBar: Int,
        beatUnit: Int,
        staffTop: Float,
        color: Int,
    ) {
        val g = layout.gap
        textPaint.typeface = serifBold
        textPaint.textAlign = Paint.Align.CENTER
        textPaint.color = color
        val cx = layout.timeX + 0.72f * g
        val bpb = max(1, beatsPerBar)
        val numerator = if (bpb in DIGITS.indices) DIGITS[bpb] else bpb.toString()
        // 两位数（分子 10..16 / 分母 16、32、64）缩小字号免溢出拍号区
        textPaint.textSize = if (numerator.length > 1) 1.5f * g else 1.95f * g
        canvas.drawText(numerator, cx, staffTop + 1.68f * g, textPaint)
        val denominator = if (beatUnit in DIGITS.indices) {
            DIGITS[beatUnit]
        } else {
            beatUnit.toString()
        }
        textPaint.textSize = if (denominator.length > 1) 1.5f * g else 1.95f * g
        canvas.drawText(denominator, cx, staffTop + 3.68f * g, textPaint)
    }

    /** 画一个升/降/还原记号，中心 (cx, cy) 对准音级线/间。全部手绘，不依赖字体字形。 */
    private fun drawAccidental(canvas: Canvas, cx: Float, cy: Float, type: Int, color: Int) {
        val g = layout.gap
        strokePaint.color = color
        strokePaint.strokeWidth = max(1.2f, 0.17f * g)
        when (type) {
            ACC_SHARP -> {
                canvas.drawLine(cx - 0.22f * g, cy - 1.05f * g, cx - 0.22f * g, cy + 1.05f * g, strokePaint)
                canvas.drawLine(cx + 0.22f * g, cy - 1.05f * g, cx + 0.22f * g, cy + 1.05f * g, strokePaint)
                strokePaint.strokeWidth = max(1.6f, 0.3f * g)
                canvas.drawLine(cx - 0.42f * g, cy - 0.18f * g, cx + 0.42f * g, cy - 0.42f * g, strokePaint)
                canvas.drawLine(cx - 0.42f * g, cy + 0.42f * g, cx + 0.42f * g, cy + 0.18f * g, strokePaint)
            }
            ACC_FLAT -> {
                canvas.drawLine(cx - 0.18f * g, cy - 1.15f * g, cx - 0.18f * g, cy + 0.55f * g, strokePaint)
                path.reset()
                path.moveTo(cx - 0.18f * g, cy - 0.25f * g)
                path.cubicTo(
                    cx + 0.55f * g, cy - 0.35f * g,
                    cx + 0.55f * g, cy + 0.55f * g,
                    cx - 0.18f * g, cy + 0.55f * g,
                )
                canvas.drawPath(path, strokePaint)
            }
            ACC_NATURAL -> {
                canvas.drawLine(cx - 0.24f * g, cy - 0.55f * g, cx - 0.24f * g, cy + 1.0f * g, strokePaint)
                canvas.drawLine(cx + 0.24f * g, cy - 1.0f * g, cx + 0.24f * g, cy + 0.55f * g, strokePaint)
                strokePaint.strokeWidth = max(1.8f, 0.34f * g)
                canvas.drawLine(cx - 0.24f * g, cy - 0.42f * g, cx + 0.24f * g, cy - 0.62f * g, strokePaint)
                canvas.drawLine(cx - 0.24f * g, cy + 0.62f * g, cx + 0.24f * g, cy + 0.42f * g, strokePaint)
            }
        }
    }

    // ---- 休止符 ----

    private fun drawRests(
        canvas: Canvas,
        parsed: ParsedMidi,
        viewStart: Double,
        viewEnd: Double,
        windowSeconds: Double,
        noteColor: Int,
    ) {
        if (buf.groupCount == 0) return
        var prevEnd = viewStart
        var prevStaff = buf.gStaff[0]
        for (grp in 0 until buf.groupCount) {
            val gapStart = max(prevEnd, viewStart)
            val gapEnd = buf.gStart[grp]
            if (gapEnd - gapStart >= buf.gBeatLen[grp] * 0.92) {
                drawRestGap(canvas, parsed, gapStart, gapEnd, windowSeconds, viewStart, buf.gStaff[grp], noteColor)
            }
            if (buf.gEnd[grp] > prevEnd) prevEnd = buf.gEnd[grp]
            prevStaff = buf.gStaff[grp]
        }
        // 尾部间隔：只画到乐曲结束处，避免窗口外空白也画休止
        val tailEnd = min(viewEnd, parsed.duration)
        if (tailEnd - prevEnd >= beatLenAt(parsed, prevEnd) * 0.92 && prevEnd >= viewStart) {
            drawRestGap(canvas, parsed, max(prevEnd, viewStart), tailEnd, windowSeconds, viewStart, prevStaff, noteColor)
        }
    }

    /** 一段间隔按小节切分，每段 >= 一拍画一个休止符（全/二分/四分）。 */
    private fun drawRestGap(
        canvas: Canvas,
        parsed: ParsedMidi,
        gapStart: Double,
        gapEnd: Double,
        windowSeconds: Double,
        viewStart: Double,
        staff: Int,
        noteColor: Int,
    ) {
        var segStart = gapStart
        var guard = 0
        while (segStart < gapEnd - 1e-9 && guard++ < 64) {
            // 本段结束 = 下一条小节线或间隔结束
            var segEnd = gapEnd
            val nextBar = barStartAt(
                parsed,
                barIndexAt(parsed, segStart, beatLenAt(parsed, segStart)) + 1,
            )
            if (nextBar > segStart + 1e-9 && nextBar < segEnd) segEnd = nextBar
            val beatLen = beatLenAt(parsed, segStart)
            val segBeats = (segEnd - segStart) / beatLen
            if (segBeats >= 0.92) {
                val midT = (segStart + segEnd) / 2.0
                val cx = xForTime(midT, viewStart, windowSeconds)
                    .coerceIn(layout.musicLeft + 0.6f * layout.gap, layout.musicRight - 0.6f * layout.gap)
                drawRest(canvas, cx, segBeats, staff, noteColor)
            }
            if (segEnd <= segStart + 1e-9) break
            segStart = segEnd
        }
    }

    private fun drawRest(canvas: Canvas, cx: Float, segBeats: Double, staff: Int, noteColor: Int) {
        val g = layout.gap
        // 休止所在谱表：大谱表按邻音谱表，单谱表固定
        val useTreble = when (layout.mode) {
            MODE_TREBLE -> true
            MODE_BASS -> false
            else -> staff == 0
        }
        val middleD = if (useTreble) 34 else 22
        val middleY = yForD(middleD)
        when {
            segBeats >= 3.4 -> {
                // 全休止：挂在中线上一线（高音 D5 / 低音 F3）下方
                val lineY = yForD(middleD + 2)
                fillPaint.color = noteColor
                canvas.drawRect(cx - 0.58f * g, lineY, cx + 0.58f * g, lineY + 0.42f * g, fillPaint)
            }
            segBeats >= 1.7 -> {
                // 二分休止：坐在中线上方
                fillPaint.color = noteColor
                canvas.drawRect(cx - 0.58f * g, middleY - 0.42f * g, cx + 0.58f * g, middleY, fillPaint)
            }
            else -> {
                // 四分休止：手绘折线（不依赖 𝄽 字形）
                strokePaint.color = noteColor
                strokePaint.strokeWidth = max(1.6f, 0.24f * g)
                path.reset()
                path.moveTo(cx + 0.2f * g, middleY - 1.55f * g)
                path.lineTo(cx - 0.3f * g, middleY - 0.72f * g)
                path.lineTo(cx + 0.32f * g, middleY - 0.12f * g)
                path.lineTo(cx - 0.26f * g, middleY + 0.58f * g)
                path.lineTo(cx + 0.06f * g, middleY + 1.12f * g)
                path.lineTo(cx - 0.32f * g, middleY + 1.58f * g)
                canvas.drawPath(path, strokePaint)
            }
        }
    }

    // ---- 连音弧线 ----

    private fun drawTies(
        canvas: Canvas,
        parsed: ParsedMidi,
        channel: Int,
        viewStart: Double,
        viewEnd: Double,
        windowSeconds: Double,
        noteColor: Int,
        accentColor: Int,
    ) {
        val notes = parsed.notesByChannel[channel].orEmpty()
        if (notes.isEmpty()) return
        val g = layout.gap
        strokePaint.strokeWidth = max(1.2f, 0.15f * g)
        for (i in 0 until buf.count) {
            val note = notes[buf.idx[i]]
            val tol = max(0.025, buf.beatLen[i] * 0.09)
            // 同音高相邻音间隔极小：连音线
            var tieEndX = -1f
            var j = buf.idx[i] + 1
            var scanned = 0
            while (j < notes.size && scanned++ < 64) {
                val next = notes[j]
                // 提前终止只在输入确已按 start 升序时成立（collect 已校验）
                if (collectInputSorted && next.start > note.end + tol) break
                if (next.pitch == note.pitch && next.start > note.start &&
                    next.start >= note.end - tol
                ) {
                    tieEndX = if (next.start >= viewEnd) {
                        layout.musicRight
                    } else {
                        xForTime(max(next.start, viewStart), viewStart, windowSeconds)
                    }
                    break
                }
                j++
            }
            if (tieEndX < 0f) {
                // 时值跨小节：从音符头画弧线到音符结束处（简化，不拆分音符）
                val nextBar = barStartAt(
                    parsed,
                    barIndexAt(parsed, note.start, beatLenAt(parsed, note.start)) + 1,
                )
                val crosses = nextBar < note.end - 1e-6
                if (crosses) {
                    tieEndX = if (note.end >= viewEnd) {
                        layout.musicRight
                    } else {
                        xForTime(note.end, viewStart, windowSeconds)
                    }
                }
            }
            if (tieEndX < 0f) continue
            val x1 = buf.x[i] + buf.headDx[i] + 0.55f * g
            val x2 = tieEndX - 0.55f * g
            if (x2 - x1 < 0.7f * g) continue
            val dir = if (buf.stemDir[i] < 0) -1f else 1f // 弧线在符干反侧
            val yBase = buf.y[i] + dir * 0.78f * g
            val arcH = min(0.95f * g, (x2 - x1) * 0.16f + 0.3f * g)
            strokePaint.color = if (buf.active[i] == 1) accentColor else noteColor
            path.reset()
            path.moveTo(x1, yBase)
            path.quadTo((x1 + x2) / 2f, yBase + dir * arcH * 2f, x2, yBase)
            canvas.drawPath(path, strokePaint)
        }
    }

    // ---- 符干 / 符尾 ----

    private fun drawStemsAndFlags(canvas: Canvas, noteColor: Int, accentColor: Int) {
        val g = layout.gap
        linePaint.strokeWidth = max(1.2f, 0.16f * g)
        // 符干按子组画一根（和弦共干）；全是全音符的子组无干
        for (grp in 0 until buf.groupCount) {
            for (staff in 0..1) {
                val sub = grp * 2 + staff
                if (buf.subCount[sub] == 0 || buf.subHasStem[sub] == 0) continue
                val dir = buf.subStemDir[sub]
                val yFrom = if (dir > 0) buf.subMaxY[sub] else buf.subMinY[sub]
                linePaint.color = if (buf.subActive[sub] == 1) accentColor else noteColor
                canvas.drawLine(buf.subStemX[sub], yFrom, buf.subStemX[sub], buf.subStemEndY[sub], linePaint)
            }
        }
        // 未连梁的八分/十六分画符尾（每子组一份，尾数取子组最大值）
        strokePaint.strokeWidth = max(1.4f, 0.26f * g)
        for (grp in 0 until buf.groupCount) {
            for (staff in 0..1) {
                val sub = grp * 2 + staff
                if (buf.subCount[sub] == 0 || buf.subBeamSeq[sub] != 0) continue
                val tails = buf.subTailsMax[sub]
                if (tails <= 0) continue
                val dir = buf.subStemDir[sub]
                val stemEndY = buf.subStemEndY[sub]
                strokePaint.color = if (buf.subActive[sub] == 1) accentColor else noteColor
                for (t in 0 until tails) {
                    val y0 = stemEndY + dir * t * 0.72f * g
                    path.reset()
                    path.moveTo(buf.subStemX[sub], y0)
                    path.cubicTo(
                        buf.subStemX[sub] + 0.95f * g, y0 + dir * 0.28f * g,
                        buf.subStemX[sub] + 1.05f * g, y0 + dir * 0.95f * g,
                        buf.subStemX[sub] + 0.35f * g, y0 + dir * 1.45f * g,
                    )
                    canvas.drawPath(path, strokePaint)
                }
            }
        }
    }

    // ---- 连梁 ----

    private fun drawBeams(canvas: Canvas, noteColor: Int, accentColor: Int) {
        val g = layout.gap
        linePaint.strokeWidth = max(2f, 0.44f * g)
        for (seq in 0 until buf.seqCount) {
            val staff = buf.seqStaff[seq]
            linePaint.color = if (buf.seqActive[seq] == 1) accentColor else noteColor
            // 主梁
            canvas.drawLine(buf.seqX0[seq], buf.seqY0[seq], buf.seqX1[seq], buf.seqY1[seq], linePaint)
            // 副梁（十六分）：相邻两子组都是十六分则连通，否则画短梁
            val firstGrp = buf.seqFirstGroup[seq]
            val lastGrp = buf.seqLastGroup[seq]
            for (grp in firstGrp until lastGrp) {
                val subA = grp * 2 + staff
                val subB = (grp + 1) * 2 + staff
                val dir = buf.subStemDir[subA]
                val off = dir * 0.66f * g
                val a16 = buf.subTailsMax[subA] >= 2
                val b16 = buf.subTailsMax[subB] >= 2
                when {
                    a16 && b16 -> canvas.drawLine(
                        buf.subStemX[subA], buf.subBeamY[subA] + off,
                        buf.subStemX[subB], buf.subBeamY[subB] + off,
                        linePaint,
                    )
                    a16 -> {
                        val stub = min(0.95f * g, (buf.subStemX[subB] - buf.subStemX[subA]) * 0.5f)
                        canvas.drawLine(
                            buf.subStemX[subA], buf.subBeamY[subA] + off,
                            buf.subStemX[subA] + stub, buf.subBeamY[subA] + off,
                            linePaint,
                        )
                    }
                    b16 -> {
                        val stub = min(0.95f * g, (buf.subStemX[subB] - buf.subStemX[subA]) * 0.5f)
                        canvas.drawLine(
                            buf.subStemX[subB] - stub, buf.subBeamY[subB] + off,
                            buf.subStemX[subB], buf.subBeamY[subB] + off,
                            linePaint,
                        )
                    }
                }
            }
        }
    }

    // ---- 音符头 / 加线 / 附点 / 记号 ----

    private fun drawHeads(canvas: Canvas, noteColor: Int, accentColor: Int) {
        val g = layout.gap
        val headRx = 0.64f * g
        val headRy = 0.46f * g
        for (i in 0 until buf.count) {
            val color = if (buf.active[i] == 1) accentColor else noteColor
            val cx = buf.x[i] + buf.headDx[i]
            val cy = buf.y[i]
            // 加线
            drawLedgerLines(canvas, buf.d[i], buf.staff[i], cx, color)
            // 临时记号
            if (buf.acc[i] != ACC_NONE) {
                drawAccidental(canvas, cx - headRx - 0.52f * g + buf.accDx[i], cy, buf.acc[i], color)
            }
            // 正在响的音加一圈光晕
            if (buf.active[i] == 1) {
                fillPaint.color = accentColor
                fillPaint.alpha = 56
                canvas.drawCircle(cx, cy, 1.25f * g, fillPaint)
                fillPaint.alpha = 255
            }
            // 音符头（倾斜椭圆；全音符略宽，空心/实心按时值）
            val rx = if (buf.cat[i] == 0) headRx * 1.18f else headRx
            canvas.save()
            canvas.translate(cx, cy)
            canvas.rotate(-18f)
            rectF.set(-rx, -headRy, rx, headRy)
            if (CAT_HOLLOW[buf.cat[i]]) {
                strokePaint.color = color
                strokePaint.strokeWidth = max(1.4f, 0.27f * g)
                canvas.drawOval(rectF, strokePaint)
            } else {
                fillPaint.color = color
                canvas.drawOval(rectF, fillPaint)
            }
            canvas.restore()
            // 附点（在线上时上移半间）
            if (CAT_DOTTED[buf.cat[i]]) {
                val dotY = if (buf.d[i] % 2 == 0) cy - 0.5f * g else cy
                fillPaint.color = color
                canvas.drawCircle(cx + rx + 0.52f * g, dotY, max(1.6f, 0.17f * g), fillPaint)
            }
        }
    }

    private fun drawLedgerLines(canvas: Canvas, d: Int, staff: Int, cx: Float, color: Int) {
        val g = layout.gap
        // 谱表线音级范围：高音 E4..F5（30..38），低音 G2..A3（18..26），均为偶数
        val loD = if (staff == 0) 30 else 18
        val hiD = if (staff == 0) 38 else 26
        if (d in loD..hiD) return
        linePaint.color = color
        linePaint.strokeWidth = max(1f, 0.12f * g)
        val halfW = 1.05f * g
        if (d > hiD) {
            var ld = hiD + 2
            while (ld <= d) {
                val y = yForD(ld)
                canvas.drawLine(cx - halfW, y, cx + halfW, y, linePaint)
                ld += 2
            }
        } else {
            var ld = loD - 2
            while (ld >= d) {
                val y = yForD(ld)
                canvas.drawLine(cx - halfW, y, cx + halfW, y, linePaint)
                ld -= 2
            }
        }
    }

    private fun ellipsize(text: String, maxWidthPx: Float): String {
        if (textPaint.measureText(text) <= maxWidthPx) return text
        var count = textPaint.breakText(text, true, maxWidthPx, null)
        // 不切开代理对（emoji 等），截断点落在高代理上就再退一格
        if (count > 1 && count - 1 < text.length &&
            Character.isHighSurrogate(text[count - 2])
        ) {
            count--
        }
        return if (count > 1) text.substring(0, count - 1) + "…" else "…"
    }
}
