package ci.kz.kotiya.midiplayer.core2

import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.os.Process
import androidx.core.content.ContextCompat
import ci.kz.kotiya.midiplayer.NativeSynth
import ci.kz.kotiya.midiplayer.NoteBlockMapping
import ci.kz.kotiya.midiplayer.NoteBlockSynth
import ci.kz.kotiya.midiplayer.RepeatMode
import ci.kz.kotiya.midiplayer.SoundFontEntry
import ci.kz.kotiya.midiplayer.SoundFontStore
import ci.kz.kotiya.midiplayer.SoundFontValidator
import ci.kz.kotiya.midiplayer.SoundMode
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlin.math.ceil
import kotlin.math.pow
import kotlin.math.roundToInt

/**
 * core2 全新播放引擎（单例，Activity 与 [CorePlaybackService] 共用）。
 *
 * 发声复用旧 native 接口：音符盒 [NoteBlockSynth]/[NoteBlockMapping] 与
 * SF2 [NativeSynth]（renderMix 混音）；本类按 [CoreParsed.events] 事件表
 * 在渲染线程分段调度，AudioTrack 以设备原生采样率直出。
 * 所有控制操作串行化到单线程 executor；播放中对合成器的突变排队到
 * 渲染线程块间执行（native 非线程安全），试听走独立线程同理。
 *
 * 依赖的同包接口约定（CoreMidi/CoreLibrary 并行路，集成时以此为准）：
 * - `CoreTrack(id: String, title: String, file: File, duration: Double,
 *   channelCount: Int, noteCount: Int)`
 * - `CoreNote(id: Int, start: Double, end: Double, pitch: Int,
 *   channel: Int, velocity: Int)`，[CoreParsed.notes] 按 start 升序。
 * - `CoreEvent(time: Double, tick: Int, kind: Int, channel: Int,
 *   data1: Int, data2: Int)`，kind 为状态字节高半字节 0x90/0x80/
 *   0xC0/0xB0/0xE0/0xD0/0xA0，[CoreParsed.events] 按 time 升序。
 * - `CoreParsed(title, duration: Double, notes, channels, events,
 *   lyrics, ...)`；本类只用 duration/notes/events，不碰 channels/
 *   lyrics 的元素类型。
 * - `CoreParsed.chaseState(atSeconds: Double):
 *   Map<Int, CoreChannelState>`：含 atSeconds 时刻事件的 16 通道
 *   快照（program/controls 最后值/pitchBend/bendRangeSemitones，
 *   CC121 已清旧值）。本类转成回放表按 bank→program→CC→弯音
 *   重排回放；与调度起点同刻的 program/CC/弯音会被重复派发
 *   一次，均为幂等赋值无副作用。chaseState 抛异常时自扫兜底。
 * - `object CoreMidi { fun parse(data: ByteArray): CoreParsed }`：
 *   [load] 读 [CoreTrack.file] 后调用；调用方已解析时用 [loadParsed]
 *   免去此依赖。解析失败抛异常，message 直接展示给用户。
 *
 * 持久化沿用旧 prefs「midi_player」键：sound_mode / soundfont_id /
 * transpose / master_volume / repeat_mode，与旧引擎互通。
 * 断点续播由本类统一接线：暂停/切歌/停止/删除/播放中每 5 秒
 * 经 CoreLibrary 单例 saveResume 落盘；[load] 的 startAt<=0 时
 * 自动读断点恢复（显式传 >0 以传入为准），上下首/队列点播
 * 同样恢复，自动连播下一首从头播。
 */
data class CorePlayerState(
    val currentTrack: CoreTrack? = null,
    /** 当前曲显示名（别名>去哈希>未命名编号，同曲库口径）。 */
    val currentDisplayTitle: String? = null,
    val parsed: CoreParsed? = null,
    val isPlaying: Boolean = false,
    val isPreparing: Boolean = false,
    // 进度不在这里（高频变化会整屏重组）：走 positionFlow/positionNow。
    val duration: Double = 0.0,
    /** 变速 0.5..1.5。 */
    val rate: Float = 1.0f,
    val repeatMode: RepeatMode = RepeatMode.LIST,
    /** 移调半音数 -12..12（鼓通道 9 不移）。 */
    val transpose: Int = 0,
    /** 主音量 0.05..1（真静音走通道静音，不靠推子归零）。 */
    val masterVolume: Float = 1f,
    /** AB 循环区间（秒），null 表示未设。 */
    val abStart: Double? = null,
    val abEnd: Double? = null,
    /** 睡眠定时剩余分钟（向上取整显示），null = 未开。 */
    val sleepMinutes: Int? = null,
    /** 练习提速：AB 循环每跳一圈倍速 +0.05，上限 1.5。 */
    val practiceSpeedUp: Boolean = false,
    val mutedChannels: Set<Int> = emptySet(),
    val soloChannels: Set<Int> = emptySet(),
    /** 每轨用户音量乘子 0.05..1，缺省 1。 */
    val channelUserVolumes: Map<Int, Float> = emptyMap(),
    /** 每轨用户声像偏移 -1..1（叠加曲目 CC10），缺省 0。 */
    val channelUserPans: Map<Int, Float> = emptyMap(),
    val soundMode: SoundMode = SoundMode.NOTEBLOCK,
    val soundFontId: String = SoundFontStore.TIMGM6MB_ID,
    val soundFontName: String = "TimGM6mb（内置）",
    val soundFontLoading: Boolean = false,
    /** 当前队列与下标（-1 = 当前曲不在队列内）。 */
    val queue: List<CoreTrack> = emptyList(),
    val queueIndex: Int = -1,
    val errorMessage: String? = null,
    /** 最近打开失败的曲 id（点按重试，不做死钮）。 */
    val failedTrackId: String? = null,
)

object CorePlayer {
    const val MIN_VOLUME = 0.05f
    val speeds = listOf(0.5f, 0.75f, 1.0f, 1.25f, 1.5f)

    // 采样率（init 探测）：48kHz 优先（与 iOS
    // setPreferredSampleRate(48000) 对齐，合成与 AudioTrack
    // 同率）；设备不支持 48k 时回退原生率，探测不到/离谱
    // 回退 44100。
    @Volatile private var sampleRate = 44100

    // 路由变化（蓝牙/USB/耳机插拔）后重探得到的新采样率：
    // 播放/试听中不中途换合成器（会断声+丢状态），挂起
    // 到下次开播/试听前应用，见 applyPendingSampleRateLocked。
    @Volatile private var pendingSampleRate: Int? = null

    private val audioDeviceCallback = object : AudioDeviceCallback() {
        override fun onAudioDevicesAdded(
            addedDevices: Array<out AudioDeviceInfo>?,
        ) {
            controlExecutor.execute { reprobeSampleRate() }
        }

        override fun onAudioDevicesRemoved(
            removedDevices: Array<out AudioDeviceInfo>?,
        ) {
            controlExecutor.execute { reprobeSampleRate() }
        }
    }

    // 2048 帧/块：事件按帧偏移在块内分段派发（调度提前量 = 一块 +
    // AudioTrack 缓冲，锚点按已排队帧数补偿回可听位置）；
    // 块太小则 JNI/write 频繁且抗抖动差。
    private const val CHUNK_FRAMES = 2048

    // 小于 64 帧（约 1.4ms）的片段不单独渲染，攒够再一次 render，
    // 密集事件时避免几十次小 JNI 调用，时序误差 <1.4ms。
    private const val MIN_SEGMENT_FRAMES = 64
    private const val TAIL_SECONDS = 0.8
    private const val PREFS_NAME = "midi_player"
    private const val PREF_SOUND_MODE = "sound_mode"
    private const val PREF_SOUNDFONT = "soundfont_id"
    private const val PREF_TRANSPOSE = "transpose"
    private const val PREF_MASTER_VOLUME = "master_volume"
    private const val PREF_REPEAT_MODE = "repeat_mode"
    private const val PREF_PRACTICE = "practice_speed_up"

    private val _state = MutableStateFlow(CorePlayerState())
    val state: StateFlow<CorePlayerState> = _state.asStateFlow()

    // 低频进度（约 4 次/秒）给进度条/时间文字等叶子组件；
    // 卷帘类高频绘制用 positionNow() + 帧时钟插值。
    private val _positionFlow = MutableStateFlow(0.0)
    val positionFlow: StateFlow<Double> = _positionFlow.asStateFlow()

    // 进度锚点三元组整体快照发布，避免 UI 读到新位置+旧时间戳瞬跳。
    private data class Anchor(
        val position: Double, val nanos: Long, val playing: Boolean,
        // 锚点建立时的倍率快照：变速/练习提速改 rate 后，
        // 旧锚点不许按新倍率外推（播放头假跳一个缓冲量）
        val rate: Float = 1.0f,
    )

    @Volatile private var anchor = Anchor(0.0, 0L, false)
    // 派发前沿：渲染已派发事件到的位置，领先可听位置约
    // 一个 AudioTrack 缓冲。补触发长音必须按前沿取活跃音：
    // 按可听位置补的音，其 noteOff 可能已派发完，补后永不
    // 释放 = 粘音；前沿前开始的音按可听取又会漏补丢音。
    @Volatile private var dispatchPosition: Double = 0.0
    @Volatile private var lastPosition: Double = 0.0

    /** 当前播放进度（秒），UI 帧时钟调用，不走 StateFlow。 */
    fun positionNow(): Double {
        val snap = anchor
        if (!snap.playing) {
            return if (lastPosition.isFinite()) maxOf(0.0, lastPosition)
            else 0.0
        }
        val elapsed = (System.nanoTime() - snap.nanos) / 1_000_000_000.0
        val duration = _state.value.duration
        val safeRate = if (snap.rate.isFinite()) {
            snap.rate.toDouble().coerceIn(0.5, 1.5)
        } else {
            1.0
        }
        val pos = snap.position + elapsed * safeRate
        if (!pos.isFinite()) return maxOf(0.0, snap.position)
        return if (duration > 0 && duration.isFinite()) {
            pos.coerceIn(0.0, duration)
        } else {
            maxOf(0.0, pos)
        }
    }

    private fun setAnchor(position: Double, playing: Boolean) {
        // NaN/Inf 绝不入锚点：一旦写入后续进度全部被污染。
        val safe = if (position.isFinite()) maxOf(0.0, position) else 0.0
        anchor = Anchor(
            safe, System.nanoTime(), playing,
            if (rate.isFinite()) rate else 1.0f,
        )
        lastPosition = safe
        _positionFlow.value = safe
    }

    private lateinit var appContext: Context
    val isInitialized: Boolean get() = ::appContext.isInitialized

    private val controlExecutor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "core2-control").apply { isDaemon = true }
    }
    // 非播放试听渲染专用线程：不在 control 线程阻塞写约 0.9 秒，
    // 期间暂停/切歌/音量不排队等它播完。
    private val previewExecutor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "core2-preview").apply { isDaemon = true }
    }
    // 播放中试听的延时 noteOff 专用调度线程。
    private val previewOffExecutor =
        Executors.newSingleThreadScheduledExecutor { r ->
            Thread(r, "core2-preview-off").apply { isDaemon = true }
        }
    // SF2 preset 采样页预热 + 延后 destroy（与预热同池串行）。
    private val prewarmExecutor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "core2-prewarm").apply { isDaemon = true }
    }
    @Volatile private var prewarmFuture: java.util.concurrent.Future<*>? =
        null

    // 试听代际：开播/停渲染/焦点丢失时递增，试听逐块自检放弃。
    private val previewGeneration =
        java.util.concurrent.atomic.AtomicInteger(0)
    @Volatile private var previewFuture: java.util.concurrent.Future<*>? =
        null

    /**
     * 作废试听并等试听线程退出（control 线程调用）。
     * 返回 false = 超时未退，调用方不得启渲染/destroy 与它并发。
     */
    private fun cancelPreviewAndWait(): Boolean {
        previewGeneration.incrementAndGet()
        // 主播放/切歌/切音色接管：预览会话一并清，
        // 不留假播放/暂停态（旧版只作废代际，
        // gamePreviewPlaying 永真）
        clearGamePreviewSession()
        val future = previewFuture ?: return true
        if (future.isDone) return true
        return try {
            future.get(2, TimeUnit.SECONDS)
            true
        } catch (_: java.util.concurrent.TimeoutException) {
            false
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            false
        } catch (_: Exception) {
            true // 试听任务自身已处理异常，finally 清理已跑完
        }
    }

    @Volatile private var queue: List<CoreTrack> = emptyList()
    // 队列读写同一把锁（UI/曲库/控制线程都会碰）；发布时拷贝快照。
    private val queueLock = Any()
    // 当前曲被移出队列时记下的原下一首（removedId to nextId），
    // 播完/手动下一首优先跳它；queueLock 保护。
    private var removedCurrentNext: Pair<String, String>? = null

    // 加载代际 + 待加载曲：连点 next/选曲以 pending 算下标，
    // 过期 load 在 parse 前后校验丢弃（不出声、不记最近）。
    private val loadGeneration =
        java.util.concurrent.atomic.AtomicInteger(0)
    private val loadLock = Any()
    @Volatile private var pendingTrackId: String? = null
    // 待加载曲的 autoplay 意图：加载中 pause/toggle/stop/play
    // 同步改它（control 线程被 parse 占着，排队改来不及取消出声）。
    @Volatile private var pendingAutoplay: Boolean = false
    @Volatile private var pendingForceZero: Boolean = false
    // 加载中控制意图序号：pause/stop 的排队兜底任务靠它判过期，
    // 后来的 play/toggle 意图不被先排队的 pause 反杀。
    private val pendingIntentSeq =
        java.util.concurrent.atomic.AtomicInteger(0)
    @Volatile private var lastResumeSaveMs: Long = 0L
    @Volatile private var mutedChannels: Set<Int> = emptySet()
    @Volatile private var soloChannels: Set<Int> = emptySet()
    // 每轨用户音量/声像：写时拷贝快照，渲染线程读、控制线程写。
    @Volatile private var userVolumes = FloatArray(16) { 1f }
    @Volatile private var userPans = FloatArray(16)
    private val masterVolumeScheduled =
        java.util.concurrent.atomic.AtomicBoolean(false)
    // 主音量落盘节流：拖动逐帧只改内存/状态，prefs
    // 至多 250ms 写一次且尾值必落（延迟任务读最新值）
    @Volatile private var masterVolumePersistMs: Long = 0L
    private val masterVolumePersistScheduled =
        java.util.concurrent.atomic.AtomicBoolean(false)
    private val channelVolumeScheduled =
        Array(16) { java.util.concurrent.atomic.AtomicBoolean(false) }
    private val channelPanScheduled =
        Array(16) { java.util.concurrent.atomic.AtomicBoolean(false) }

    // 出声掩码快照：dispatch 每事件查一次，Set<Int> contains
    // 会装箱；掩码数组零装箱。muted/solo 变更后整体重算发布。
    @Volatile private var audibleMask = BooleanArray(16) { true }

    private fun refreshAudibleMask() {
        val muted = mutedChannels
        val solo = soloChannels
        audibleMask = BooleanArray(16) { channel ->
            channel !in muted && (solo.isEmpty() || channel in solo)
        }
    }

    /** 通道当前是否出声：未静音，且（无 solo 或在 solo 集合内）。 */
    private fun isAudible(channel: Int): Boolean =
        channel in 0..15 && audibleMask[channel]

    @Volatile private var rate: Float = 1.0f
    @Volatile private var repeatMode: RepeatMode = RepeatMode.LIST
    @Volatile private var transpose: Int = 0
    @Volatile private var masterVolume: Float = 1f
    @Volatile private var abStart: Double? = null
    @Volatile private var abEnd: Double? = null
    /** 睡眠定时剩余秒（只在渲染播放时按真实时间递减），null = 未开。 */
    @Volatile private var sleepRemaining: Double? = null
    @Volatile private var practiceSpeedUp: Boolean = false
    // renderMix 已失败退音符盒标记：防每块重复报错/重复补触发。
    @Volatile private var sf2RenderFailed: Boolean = false
    @Volatile private var generation: Int = 0

    // 当前曲派生数据（load 时算好，渲染/试听线程读）。
    @Volatile private var maxNoteDuration: Double = 0.0
    @Volatile private var usedChannels: Set<Int> = emptySet()

    // 合成器句柄：音符盒独立；SF2 全局单库（core2 不做每轨音色）。
    @Volatile private var noteBlockHandle: Long = 0L
    @Volatile private var fontHandle: Long = 0L
    @Volatile private var loadedFontId: String? = null
    // renderChunk 快照（句柄变化时控制线程刷新，渲染线程只读引用）。
    private val emptyFontHandles = LongArray(0)
    @Volatile private var renderFontHandles: LongArray = emptyFontHandles
    @Volatile private var renderNoteBlockHandle: Long = 0L

    private lateinit var soundFontStore: SoundFontStore
    @Volatile private var selectedFont: SoundFontEntry? = null
    @Volatile private var soundMode: SoundMode = SoundMode.NOTEBLOCK

    /** 当前是否走 SF2 发声（模式为真实乐器且句柄就绪；否则退音符盒）。 */
    private fun useSf2(): Boolean =
        soundMode == SoundMode.REAL && fontHandle != 0L

    // 通道状态跟踪（两模式共用；音符盒靠它映射乐器/增益/声像/弯音，
    // 静音恢复与 seek chase 靠它补状态）。渲染线程写、控制线程读，
    // 突变经 synthOps 串行化到渲染线程，见 postSynthOp。
    private val channelPrograms = IntArray(16)
    private val channelVolumes = FloatArray(16) { 100f / 127f }
    private val channelExpressions = FloatArray(16) { 1f }
    private val channelPans = FloatArray(16)
    private val channelBends = FloatArray(16) // 半音
    private val channelPedals = BooleanArray(16)
    // CC66 选择延音（sostenuto）/ CC67 弱音踏板 / CC1 调制轮
    // 跟踪：SF2 的 TSF 不保证实现 66/67，语义在 Kotlin 层
    // 统一实现（66 计数扣留、67 增益减半），1 转发 SF2、
    // 音符盒走 native 颤音。chase/seek 靠跟踪恢复。
    private val channelSostenuto = BooleanArray(16)
    private val channelSoftPedals = BooleanArray(16)
    private val channelModulations = FloatArray(16)
    // CC7/CC11 增益曲线缓存 (v/127)^1.6（与 iOS ccGainTable
    // 同口径）：noteOn 热路径免逐音两次 pow。
    private val channelVolumeCurves = FloatArray(16) {
        (100.0 / 127.0).pow(1.6).toFloat()
    }
    private val channelExpressionCurves = FloatArray(16) { 1f }

    // noteOn/noteOff 计数配对表（下标 channel*128+移调后音高）：
    // Kestrel 合并的 N 个重复音只发一个声部，N 个 noteOff
    // 逐个递减、归零才真正转发释放，不误杀同音高合法长音；
    // 预算/过期丢弃的 noteOn 不计数，其 noteOff 到达时计数
    // 为 0 直接抑制。补触发按活跃音总数计数。seek/reset/
    // 静音/CC120/CC123 清表。渲染/试听/control 经 synthOps
    // 串行化后访问，不加锁。
    private val noteHoldCounts = IntArray(16 * 128)
    // CC66 踩下瞬间正在保持的音高快照 + 已计数归零但被
    // sostenuto 扣留待抬起释放的音高。
    private val sostenutoCaptured = BooleanArray(16 * 128)
    private val sostenutoPendingRelease = BooleanArray(16 * 128)
    // CC120/CC123 最近发生位置：取消静音补触发时不复活
    // 已被全停的长音（seek 时清零，见 applyStateAt）。
    private val channelAllOffAt = DoubleArray(16) { -1.0 }
    // RPN 弯音范围（半音，默认 ±2）：吉他/合成曲常设 ±12，
    // 固定 ±2 换算弯音幅度全错。
    private val channelBendRanges = FloatArray(16) { 2f }
    // 音符盒已发送的增益/声像/弯音（NaN=未知）：noteOn 前只在
    // 变化时同步，密集曲每音省 3 次冗余 JNI。凡直接调
    // NoteBlockSynth.setChannel* 处同步更新本缓存；native
    // reset/新建句柄后整体失效（fill NaN）。
    private val sentNoteBlockGain = FloatArray(16) { Float.NaN }
    private val sentNoteBlockPan = FloatArray(16) { Float.NaN }
    private val sentNoteBlockBend = FloatArray(16) { Float.NaN }

    private fun invalidateNoteBlockSent() {
        sentNoteBlockGain.fill(Float.NaN)
        sentNoteBlockPan.fill(Float.NaN)
        sentNoteBlockBend.fill(Float.NaN)
    }

    private fun sendNoteBlockGain(channel: Int) {
        val gain = effectiveNoteBlockGain(channel)
        NoteBlockSynth.setChannelGain(noteBlockHandle, channel, gain)
        sentNoteBlockGain[channel] = gain
    }

    private fun sendNoteBlockPan(channel: Int) {
        val pan = effectivePan(channel)
        NoteBlockSynth.setChannelPan(noteBlockHandle, channel, pan)
        sentNoteBlockPan[channel] = pan
    }

    private fun sendNoteBlockBend(channel: Int, bend: Float) {
        NoteBlockSynth.setChannelBend(noteBlockHandle, channel, bend)
        sentNoteBlockBend[channel] = bend
    }
    private val rpnMsb = IntArray(16) { -1 }
    private val rpnLsb = IntArray(16) { -1 }

    @Volatile private var renderThread: Thread? = null
    // 当前渲染的 AudioTrack：停播时 pause+flush 清已排队音频，
    // 否则暂停/seek 后旧尾巴与新段叠加，且阻塞 write 不返回
    // 会让旧线程与新线程同时出声。
    @Volatile private var currentTrack: AudioTrack? = null

    // native 合成器非线程安全：播放/试听中控制侧突变排队到
    // 渲染/试听线程块间执行，避免与 render 并发进 native。
    private val synthOps =
        java.util.concurrent.ConcurrentLinkedQueue<() -> Unit>()

    private fun previewActive(): Boolean =
        previewFuture?.let { !it.isDone } == true

    private fun postSynthOp(op: () -> Unit) {
        // 以渲染/试听线程存活为准而非 isPlaying：播完回调未到时
        // isPlaying 仍 true 但线程已死，排队会滞留到下一首；
        // 停渲染超时僵尸线程还活着时 isPlaying 已 false，
        // 直接执行会并发进 native。线程活着就排队，死了才直执行。
        if (renderThread?.isAlive == true || previewActive()) {
            synthOps.add(op)
            while (synthOps.size > 256) synthOps.poll()
        } else {
            drainSynthOps()
            op()
        }
    }

    private fun drainSynthOps() {
        var budget = 512
        while (budget-- > 0) {
            val op = synthOps.poll() ?: break
            try {
                op()
            } catch (_: Exception) {
                // 单个控制操作失败不拖垮渲染线程
            }
        }
    }

    @Volatile private var audioFocusRequest: AudioFocusRequest? = null
    private val resumeOnFocusGain =
        java.util.concurrent.atomic.AtomicBoolean(false)
    // duck 乘子（0..1）：只在收到 CAN_DUCK 回调时压低，GAIN 恢复，
    // 不改用户主音量。
    @Volatile private var duckFactor: Float = 1f

    // MARK: - 初始化与持久化

    fun init(context: Context) {
        if (::appContext.isInitialized) return
        appContext = context.applicationContext
        // 曲库单例尽早建立：面板/服务/断点读写共用同一实例。
        runCatching { CoreLibrary.getInstance(appContext) }
        try {
            sampleRate = probeSampleRate()
            // 路由变化重探：蓝牙/USB 输出的原生率常与扬声器
            // 不同，旧版 init 探一次定终身，换路由后合成器/
            // AudioTrack 恒被系统重采样甚至初始化失败。
            val audioManager = appContext.getSystemService(
                Context.AUDIO_SERVICE,
            ) as? AudioManager
            audioManager?.registerAudioDeviceCallback(
                audioDeviceCallback, null,
            )
        } catch (_: Exception) {
            // 探测失败保持 44100，不影响播放
        }
        val prefs = appContext.getSharedPreferences(
            PREFS_NAME, Context.MODE_PRIVATE,
        )
        soundMode = if (
            prefs.getString(PREF_SOUND_MODE, SoundMode.NOTEBLOCK.name) ==
            SoundMode.REAL.name
        ) {
            SoundMode.REAL
        } else {
            SoundMode.NOTEBLOCK
        }
        transpose = prefs.getInt(PREF_TRANSPOSE, 0).coerceIn(-12, 12)
        // 主音量自愈：持久化被写成 0/NaN 时恢复 80% 并落盘；
        // 其余钳到下限 0.05（与推子口径一致）。
        val savedVolume = prefs.getFloat(PREF_MASTER_VOLUME, 1f)
        masterVolume = if (!savedVolume.isFinite() || savedVolume < 0.02f) {
            0.8f
        } else {
            savedVolume.coerceIn(MIN_VOLUME, 1f)
        }
        if (masterVolume != savedVolume) {
            prefs.edit().putFloat(PREF_MASTER_VOLUME, masterVolume).apply()
        }
        repeatMode = try {
            RepeatMode.valueOf(
                prefs.getString(PREF_REPEAT_MODE, RepeatMode.LIST.name)
                    ?: RepeatMode.LIST.name,
            )
        } catch (_: Exception) {
            RepeatMode.LIST
        }
        practiceSpeedUp = prefs.getBoolean(PREF_PRACTICE, false)
        soundFontStore = SoundFontStore(appContext)
        val savedFontId = prefs.getString(
            PREF_SOUNDFONT, SoundFontStore.TIMGM6MB_ID,
        )
        // 保存的全局库若未下载/已不存在：切随包 TimGM6mb 并提示、
        // 落盘，不留「选中却播不了」的悬空状态。
        val restored = soundFontStore.entryForSavedId(savedFontId)
        val restoredUsable = restored.isAvailable
        selectedFont = if (restoredUsable) {
            restored
        } else {
            soundFontStore.fallbackEntry()
        }
        if (!restoredUsable && savedFontId != null &&
            savedFontId != SoundFontStore.TIMGM6MB_ID
        ) {
            prefs.edit()
                .putString(PREF_SOUNDFONT, SoundFontStore.TIMGM6MB_ID)
                .apply()
        }
        _state.update {
            it.copy(
                soundMode = soundMode,
                transpose = transpose,
                masterVolume = masterVolume,
                repeatMode = repeatMode,
                practiceSpeedUp = practiceSpeedUp,
                soundFontId = selectedFont!!.id,
                soundFontName = selectedFont!!.name,
                errorMessage = if (!restoredUsable && savedFontId != null &&
                    savedFontId != SoundFontStore.TIMGM6MB_ID
                ) {
                    if (restored.isDownloadable) {
                        "「${restored.shortName}」尚未下载，已先切到随包的 " +
                            "TimGM6mb，可在音色窗下载后选用"
                    } else {
                        "保存的音色库已不存在，已切到随包的 TimGM6mb"
                    }
                } else {
                    it.errorMessage
                },
            )
        }
        // 预提取随包 asset 库，首次切真实乐器不用等拷贝；
        // assets 缺失（开发包）只跳过，不影响其余。
        Thread({
            for (entry in soundFontStore.builtinEntries()) {
                if (entry.assetName == null) continue
                try {
                    extractBuiltinLocked(entry)
                } catch (_: Exception) {
                }
            }
        }, "core2-sf-extract").apply { isDaemon = true }.start()
        // 后台预载合成器句柄：首次播放/切真实乐器不等 native
        // create。走 control 队列与播放指令串行，竞态与原来
        // 在 startLocked 里加载一致；失败静默，正式播放时
        // ensure* 会重试并按原口径报错/回退。
        controlExecutor.execute {
            runCatching { ensureNoteBlockLocked() }
            // SF2 预载不分模式：音符盒模式也后台装好
            // 选中库句柄，首次切真实乐器不等整库加载
            run {
                val entry = selectedFont
                if (entry != null && fontHandle == 0L) {
                    runCatching {
                        installFontHandle(entry, loadFontHandle(entry))
                    }
                }
            }
        }
    }

    /** 音色库管理（列表/导入/下载进度），UI 订阅用（复用旧 store）。 */
    fun soundFonts(): SoundFontStore = soundFontStore

    fun clearError() {
        _state.update { it.copy(errorMessage = null) }
    }

    private fun reportError(message: String) {
        _state.update {
            it.copy(errorMessage = message, isPreparing = false)
        }
    }

    /**
     * 采样率探测回退链（init 与路由变化共用）：
     * 1. 输出设备明示支持 48k（getSampleRates 含 48000 或
     *    原生率即 48000）且缓冲合法 → 48000（与 iOS
     *    setPreferredSampleRate(48000) 对齐）；
     * 2. 设备明示采样率集不含 48k → 用原生率/44100，避免
     *    恒被系统重采样（旧版只看 getMinBufferSize>0，
     *    44.1k 设备也误判支持 48k）；
     * 3. 无设备信息 → 48k 缓冲合法则 48k，否则原生率，
     *    再不行 44100。
     */
    private fun probeSampleRate(): Int {
        fun bufferOk(rate: Int): Boolean = try {
            AudioTrack.getMinBufferSize(
                rate, AudioFormat.CHANNEL_OUT_STEREO,
                AudioFormat.ENCODING_PCM_16BIT,
            ) > 0
        } catch (_: Exception) {
            false
        }
        val audioManager = if (::appContext.isInitialized) {
            appContext.getSystemService(Context.AUDIO_SERVICE)
                as? AudioManager
        } else {
            null
        }
        val nativeRate = audioManager
            ?.getProperty(AudioManager.PROPERTY_OUTPUT_SAMPLE_RATE)
            ?.toIntOrNull()
        val deviceRates = try {
            audioManager
                ?.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
                ?.flatMap { it.sampleRates.asIterable() }
                ?.filter { it in 8_000..192_000 }
                ?.toSet()
                ?: emptySet()
        } catch (_: Exception) {
            emptySet()
        }
        return when {
            (48_000 in deviceRates || nativeRate == 48_000) &&
                bufferOk(48_000) -> 48_000
            deviceRates.isNotEmpty() -> when {
                // 采样全局上限 48k：原生高采样不跟
                nativeRate != null && nativeRate <= 48_000 &&
                    nativeRate in deviceRates &&
                    bufferOk(nativeRate) -> nativeRate
                44_100 in deviceRates && bufferOk(44_100) -> 44_100
                bufferOk(48_000) -> 48_000
                else -> 44_100
            }
            bufferOk(48_000) -> 48_000
            nativeRate != null && nativeRate in 22_050..48_000 &&
                bufferOk(nativeRate) -> nativeRate
            else -> 44_100
        }
    }

    /** 路由变化重探（control 线程）：播放中挂起，下次开播应用。 */
    private fun reprobeSampleRate() {
        val probed = try {
            probeSampleRate()
        } catch (_: Exception) {
            return
        }
        if (probed == sampleRate) {
            pendingSampleRate = null
            return
        }
        if (wantsPlayback || renderThread?.isAlive == true ||
            previewActive()
        ) {
            pendingSampleRate = probed
        } else {
            applySampleRateLocked(probed)
        }
    }

    /** 开播/试听前应用挂起采样率（渲染与试听已停时调用）。 */
    private fun applyPendingSampleRateLocked() {
        val pending = pendingSampleRate ?: return
        if (pending == sampleRate) {
            pendingSampleRate = null
            return
        }
        if (renderThread?.isAlive == true || previewActive()) return
        applySampleRateLocked(pending)
    }

    /**
     * 换采样率重建合成器句柄：音符盒与 SF2 都按采样率
     * 创建，旧句柄销毁后按新率重建（SF2 走原回退链）。
     * 调用方保证渲染/试听线程已停。
     */
    private fun applySampleRateLocked(newRate: Int) {
        pendingSampleRate = null
        if (newRate == sampleRate) return
        sampleRate = newRate
        if (noteBlockHandle != 0L) {
            NoteBlockSynth.destroy(noteBlockHandle)
            noteBlockHandle = 0L
            invalidateNoteBlockSent()
        }
        if (fontHandle != 0L) {
            NativeSynth.destroy(fontHandle)
            fontHandle = 0L
            loadedFontId = null
        }
        updateRenderSnapshot()
        try {
            ensureNoteBlockLocked()
            if (soundMode == SoundMode.REAL) ensureFontLocked()
        } catch (_: Exception) {
            // 重建失败留给开播路径报错/回退，不在此处崩
        }
        updateRenderSnapshot()
    }

    private fun prefs() = appContext.getSharedPreferences(
        PREFS_NAME, Context.MODE_PRIVATE,
    )

    // MARK: - 队列与加载

    private fun library(): CoreLibrary? =
        if (::appContext.isInitialized) {
            runCatching { CoreLibrary.getInstance(appContext) }
                .getOrNull()
        } else {
            CoreLibrary.peekInstance()
        }

    /** 当前曲显示名（同曲库 displayTitle 口径，消哈希）。 */
    private fun displayTitleOf(track: CoreTrack): String =
        library()?.displayTitle(track)
            ?: CoreLibrary.stripHashPrefix(track.title)
            ?: "未命名曲目"

    /** 别名/曲库变化后刷新 state 里的当前曲显示名（走带/通知读它）。 */
    fun refreshCurrentDisplayTitle() {
        val track = _state.value.currentTrack ?: return
        val title = displayTitleOf(track)
        if (title != _state.value.currentDisplayTitle) {
            _state.update { it.copy(currentDisplayTitle = title) }
            if (::appContext.isInitialized) {
                CorePlaybackService.refresh(appContext)
            }
        }
    }

    /** 保存当前曲断点（暂停/切歌/退后台/周期保存共用）。 */
    fun persistResumeNow() {
        val current = _state.value
        val track = current.currentTrack ?: return
        library()?.saveResume(
            track.id, positionNow(), current.duration,
        )
    }

    private fun persistResume(
        track: CoreTrack?,
        position: Double,
        duration: Double,
    ) {
        if (track == null) return
        library()?.saveResume(track.id, position, duration)
    }

    // 队列是否已被用户/点播显式设定：未设定时曲库刷新可填充，
    // 设定后刷新只保序更新、绝不重置成全库。queueLock 保护。
    @Volatile private var queueExplicit = false

    /** 队列快照（锁内拷贝，调用方拿到的是副本，不与写方共享）。 */
    private fun queueSnapshot(): List<CoreTrack> =
        synchronized(queueLock) { queue.toList() }

    /** 有效当前曲 id：加载中以待加载曲为准（连点 next 不原地打转）。 */
    private fun effectiveCurrentId(): String? =
        pendingTrackId ?: _state.value.currentTrack?.id

    /** 作废待加载曲（删除/stopAndClear）：代际递增，旧 load 自行丢弃。 */
    private fun invalidatePendingLoad() {
        synchronized(loadLock) {
            loadGeneration.incrementAndGet()
            pendingTrackId = null
            pendingAutoplay = false
            pendingForceZero = false
        }
    }

    /** load 结束（成功/失败）清 pending；代际已过期则不动新 load 的。 */
    private fun clearPendingIfLatest(gen: Int) {
        synchronized(loadLock) {
            if (gen == loadGeneration.get()) {
                pendingTrackId = null
                pendingAutoplay = false
                pendingForceZero = false
            }
        }
    }

    /**
     * 过期 load 丢弃收尾：有新 load 在途时状态归新 load 管，不碰；
     * 无新 load（删除/stopAndClear 作废）时落回暂停态，
     * 不留 isPreparing 卡死。
     */
    private fun discardStaleLoad() {
        if (pendingTrackId != null) return
        setAnchor(lastPosition, playing = false)
        _state.update { it.copy(isPlaying = false, isPreparing = false) }
    }

    /**
     * 曲库刷新/导入后同步队列：保现有顺序与子集（歌单/筛选队列
     * 不被冲成全库），只换新曲目对象、剔除已删曲；当前曲与
     * 播放状态不动。队列从未显式设定且为空时才填全库。
     */
    fun refreshQueueFromLibrary(tracks: List<CoreTrack>) {
        val changed = synchronized(queueLock) {
            when {
                queue.isEmpty() && !queueExplicit -> {
                    queue = tracks.toList()
                    true
                }
                queue.isEmpty() -> false
                else -> {
                    val freshById = tracks.associateBy { it.id }
                    val kept = queue.mapNotNull { freshById[it.id] }
                    if (kept == queue) {
                        false
                    } else {
                        queue = kept
                        true
                    }
                }
            }
        }
        if (changed) publishQueue()
    }

    /**
     * 曲目被删（移回收站）后调用：移出队列；删的是待加载曲
     * 作废其代际（parse 完不出声）；删的是当前曲经
     * [stopAndClearIfCurrent] 在 executor 内复检后停播清状态。
     */
    fun onTrackDeleted(id: String) {
        val normalized = CoreLibrary.normalizeId(id)
        val queueBefore = queueSnapshot()
        val deletedIndex = queueBefore.indexOfFirst {
            it.id == normalized
        }
        val wasCurrentOrPending =
            pendingTrackId == normalized ||
                _state.value.currentTrack?.id == normalized
        val wants = wantsPlayback
        // 顺延目标：队列里删后下一首（末尾回绕，随机
        // 模式随机挑一首其余的）；队列外当前曲无顺延。
        val nextTrack = if (
            wasCurrentOrPending && deletedIndex >= 0 &&
            queueBefore.size > 1
        ) {
            if (repeatMode == RepeatMode.SHUFFLE) {
                queueBefore.filter { it.id != normalized }
                    .randomOrNull()
            } else {
                queueBefore[
                    (deletedIndex + 1) % queueBefore.size
                ]
            }
        } else {
            null
        }
        val queueChanged = synchronized(queueLock) {
            if (removedCurrentNext?.first == normalized ||
                removedCurrentNext?.second == normalized
            ) {
                removedCurrentNext = null
            }
            if (queue.any { it.id == normalized }) {
                queue = queue.filter { it.id != normalized }
                true
            } else {
                false
            }
        }
        if (queueChanged) publishQueue()
        if (!wasCurrentOrPending) return
        if (pendingTrackId == normalized) {
            invalidatePendingLoad()
        }
        if (nextTrack != null) {
            // 删当前曲顺延下一首，保持播/暂停意图，
            // 不停播清屏让用户重新点。
            load(nextTrack, autoplay = wants)
        } else {
            stopAndClearIfCurrent(normalized)
        }
    }

    /** 重命名后队列/当前曲/待加载曲指向新 id，不打断播放。 */
    fun replaceTrack(oldId: String, newTrack: CoreTrack) {
        val normalized = CoreLibrary.normalizeId(oldId)
        val snapshot = synchronized(queueLock) {
            if (queue.any { it.id == normalized }) {
                queue = queue.map {
                    if (it.id == normalized) newTrack else it
                }
            }
            removedCurrentNext = removedCurrentNext?.let {
                (removed, next) ->
                when {
                    removed == normalized -> newTrack.id to next
                    next == normalized -> removed to newTrack.id
                    else -> removed to next
                }
            }
            queue.toList()
        }
        synchronized(loadLock) {
            if (pendingTrackId == normalized) {
                pendingTrackId = newTrack.id
            }
        }
        val isCurrent = _state.value.currentTrack?.id == normalized
        val effectiveId = if (isCurrent) {
            newTrack.id
        } else {
            _state.value.currentTrack?.id
        }
        _state.update {
            it.copy(
                queue = snapshot,
                currentTrack = if (isCurrent) {
                    newTrack
                } else {
                    it.currentTrack
                },
                currentDisplayTitle = if (isCurrent) {
                    displayTitleOf(newTrack)
                } else {
                    it.currentDisplayTitle
                },
                queueIndex = snapshot.indexOfFirst { t ->
                    t.id == effectiveId
                },
            )
        }
        if (isCurrent && ::appContext.isInitialized) {
            CorePlaybackService.refresh(appContext)
        }
    }

    /** 设置队列（上下首/列表/随机都以它为准），不打断当前播放。 */
    fun setQueue(tracks: List<CoreTrack>) {
        val snapshot = synchronized(queueLock) {
            queueExplicit = true
            queue = tracks.toList()
            // 新队列上下文：移出当前曲的原下一首记忆作废。
            removedCurrentNext = null
            queue.toList()
        }
        val currentId = _state.value.currentTrack?.id
        _state.update {
            it.copy(
                queue = snapshot,
                queueIndex = snapshot.indexOfFirst { t ->
                    t.id == currentId
                },
            )
        }
    }

    /** [setQueue] 别名，与旧引擎命名对齐。 */
    fun setPlaylist(tracks: List<CoreTrack>) = setQueue(tracks)

    /** 发布队列快照到 state（锁内拷贝、锁外更新，永不发活引用）。 */
    private fun publishQueue() {
        val currentId = _state.value.currentTrack?.id
        val snapshot = queueSnapshot()
        _state.update {
            it.copy(
                queue = snapshot,
                queueIndex = snapshot.indexOfFirst { t ->
                    t.id == currentId
                },
            )
        }
    }

    /** 追加到队列尾（已在队列内不重复添加）。 */
    fun enqueue(track: CoreTrack) {
        val changed = synchronized(queueLock) {
            queueExplicit = true
            if (queue.any { it.id == track.id }) {
                false
            } else {
                queue = queue + track
                true
            }
        }
        if (changed) publishQueue()
    }

    /** 插到当前曲之后（下一首播它）；无当前曲则放队首。 */
    fun playNext(track: CoreTrack) {
        // 加载中插到待加载曲之后，才是真正的「下一首」。
        val anchorId = effectiveCurrentId()
        synchronized(queueLock) {
            queueExplicit = true
            // 显式插队优先于移出当前曲记下的原下一首。
            removedCurrentNext = null
            val rest = queue.filter { it.id != track.id }
            val at = rest.indexOfFirst { it.id == anchorId }
            queue = if (at < 0) {
                listOf(track) + rest
            } else {
                rest.toMutableList().also { it.add(at + 1, track) }
            }
        }
        publishQueue()
    }

    /**
     * 按下标移出队列（不打断当前播放）。移出的是当前/待加载曲时
     * 记下原下一首 id，播完/手动下一首优先跳它（下标已失效，
     * 不能再按位置推）；队列从此算显式设定，曲库刷新不重置。
     */
    fun removeFromQueue(index: Int) {
        val effectiveId = effectiveCurrentId()
        val changed = synchronized(queueLock) {
            if (index !in queue.indices) {
                false
            } else {
                queueExplicit = true
                val removed = queue[index]
                if (removedCurrentNext?.second == removed.id) {
                    removedCurrentNext = null
                }
                if (removed.id == effectiveId) {
                    removedCurrentNext = if (queue.size > 1) {
                        val next = queue[(index + 1) % queue.size]
                        if (next.id != removed.id) {
                            removed.id to next.id
                        } else {
                            null
                        }
                    } else {
                        null
                    }
                }
                queue = queue.toMutableList().also { it.removeAt(index) }
                true
            }
        }
        if (changed) publishQueue()
    }

    /** 队列内移动（拖拽排序）；显式设定后曲库刷新不重置顺序。 */
    fun moveInQueue(fromIndex: Int, toIndex: Int) {
        val changed = synchronized(queueLock) {
            if (fromIndex !in queue.indices ||
                toIndex !in queue.indices ||
                fromIndex == toIndex
            ) {
                false
            } else {
                queueExplicit = true
                queue = queue.toMutableList().also {
                    it.add(toIndex, it.removeAt(fromIndex))
                }
                true
            }
        }
        if (changed) publishQueue()
    }

    /** 清空队列（当前曲继续播，播完即停）。 */
    fun clearQueue() {
        synchronized(queueLock) {
            queueExplicit = true
            queue = emptyList()
            removedCurrentNext = null
        }
        publishQueue()
    }

    /** 直接播放队列第 [index] 首（断点恢复见 [load]）。 */
    fun playQueueAt(index: Int) {
        val track = queueSnapshot().getOrNull(index) ?: return
        load(track, autoplay = true)
    }

    /**
     * 用户意图在播：正在播，或加载完自动播。
     * 裸 isPreparing 不算意图：暂停态切歌加载中
     * isPreparing=true 但用户没要播，算进去会让
     * 路由/中断恢复/删曲顺延擅自开播（同 iOS：
     * isPreparing 须与 pendingAutoplay 同真）。
     * 调用方审计：reprobeSampleRate 在 control
     * 单线程与 load 串行，暂停加载中立即换采样率
     * 安全（渲染已停、试听另判）；自动播加载中
     * pendingAutoplay=true 仍挂起。onTrackDeleted
     * 顺延与焦点中断恢复按真实意图，不破自动续播
     * （自然播完走 handleFinishedLocked 显式
     * autoplay，不经此判定）。
     */
    val wantsPlayback: Boolean
        get() = _state.value.isPlaying || pendingAutoplay

    /**
     * 曲库点播统一入口：点当前/待加载曲 = togglePlay，
     * 点别的曲 = 设队列 + 单次 load（断点 resume 由
     * load 内读，显式 resumePosition>0 以传入为准）。
     * 打开失败过的曲点按重试 load，不 toggle 成死钮。
     */
    fun playFromLibrary(
        track: CoreTrack,
        queue: List<CoreTrack>,
        resumePosition: Double = 0.0,
    ) {
        if (effectiveCurrentId() == track.id &&
            _state.value.failedTrackId != track.id
        ) {
            // 菜单/工具面板/随机等入口点当前曲：
            // 接管目标队列再 toggle，不整曲重载、
            // 下一首不回退旧表面队列（同 iOS
            // adoptQueue 口径）。目标队列不含当前
            // 曲时不动旧队列。
            if (queue.any { it.id == track.id }) {
                setQueue(queue)
            }
            togglePlay()
            return
        }
        setQueue(queue.ifEmpty { listOf(track) })
        load(track, autoplay = true, startAt = resumePosition)
    }

    /**
     * 加载曲目：经 CoreMidi.parseCached 解析（缓存命中免读盘）。
     * [startAt]>0 以传入位置为准；<=0 自动读该曲断点恢复
     * （无断点从头）。切歌前先保存上一曲断点。
     */
    fun load(track: CoreTrack, autoplay: Boolean, startAt: Double = 0.0) {
        loadInternal(
            track, autoplay,
            if (startAt.isFinite() && startAt > 0) startAt else null,
        ) {
            CoreMidi.parseCached(track.file)
        }
    }

    /** 自动连播专用：从头且不清除该曲已有断点。 */
    private fun loadFromStart(
        track: CoreTrack,
        autoplay: Boolean = true,
    ) {
        loadInternal(track, autoplay = autoplay, startAt = 0.0) {
            CoreMidi.parseCached(track.file)
        }
    }

    /** 调用方已解析好时直接加载，免重复解析。 */
    fun loadParsed(
        track: CoreTrack,
        parsed: CoreParsed,
        autoplay: Boolean,
        startAt: Double = 0.0,
    ) {
        loadInternal(
            track, autoplay,
            if (startAt.isFinite() && startAt > 0) startAt else null,
        ) { parsed }
    }

    private fun loadInternal(
        track: CoreTrack,
        autoplay: Boolean,
        // null = 读断点恢复；非 null = 显式位置（0 = 从头）。
        startAt: Double?,
        parse: () -> CoreParsed,
    ) {
        // 同步登记代际+pending：连点 next/选曲立刻以新曲算下标，
        // 旧 load 在 executor 里 parse 前后校验代际丢弃。
        val gen = synchronized(loadLock) {
            val next = loadGeneration.incrementAndGet()
            pendingTrackId = track.id
            pendingAutoplay = autoplay
            pendingForceZero = false
            next
        }
        // 显式点播别的曲：移出当前曲记下的原下一首作废
        // （重载被移出的当前曲本身则保留，播完仍跳原下一首）。
        synchronized(queueLock) {
            val remembered = removedCurrentNext
            if (remembered != null && track.id != remembered.first) {
                removedCurrentNext = null
            }
        }
        controlExecutor.execute {
            if (gen != loadGeneration.get()) {
                discardStaleLoad()
                return@execute
            }
            val settledPosition = positionNow()
            val previous = _state.value
            // 切歌先落上一曲断点（同曲重载也落，恢复时读回当前位置）。
            persistResume(
                previous.currentTrack,
                settledPosition,
                previous.duration,
            )
            // load 开始即落锚点+暂停/准备态：旧曲进度不再假走，
            // 界面/通知显示准备中而非播放中。
            setAnchor(settledPosition, playing = false)
            _state.update {
                it.copy(isPlaying = false, isPreparing = true)
            }
            if (!stopRenderOrReport()) {
                clearPendingIfLatest(gen)
                return@execute
            }
            if (!cancelPreviewAndWait()) {
                if (gen != loadGeneration.get()) {
                    discardStaleLoad()
                    return@execute
                }
                // cancelPreview 失败同样落锚点+暂停态，不留假播放。
                setAnchor(settledPosition, playing = false)
                _state.update { it.copy(isPlaying = false) }
                clearPendingIfLatest(gen)
                reportError("试听未结束，播放引擎忙，请稍后再切歌")
                return@execute
            }
            // parse 前再校验：停渲染/等试听期间可能已被
            // 新选曲/删除作废，过期不解析、不出声。
            if (gen != loadGeneration.get()) {
                discardStaleLoad()
                return@execute
            }
            try {
                val parsed = parse()
                // parse 后校验：连点选曲时旧曲解析完直接丢弃，
                // 不更新状态、不记最近、不 autoplay。
                if (gen != loadGeneration.get()) {
                    discardStaleLoad()
                    return@execute
                }
                val duration = when {
                    parsed.duration.isFinite() && parsed.duration > 0 ->
                        parsed.duration
                    track.duration.isFinite() && track.duration > 0 ->
                        track.duration
                    else -> 0.0
                }
                mutedChannels = emptySet()
                soloChannels = emptySet()
                refreshAudibleMask()
                userVolumes = FloatArray(16) { 1f }
                userPans = FloatArray(16)
                abStart = null
                abEnd = null
                maxNoteDuration = if (
                    parsed.maxNoteDuration.isFinite() &&
                    parsed.maxNoteDuration > 0
                ) {
                    parsed.maxNoteDuration
                } else {
                    parsed.notes.maxOfOrNull {
                        (it.end - it.start).coerceAtLeast(0.0)
                    } ?: 0.0
                }
                // channels 只含 有音符通道，与扫 notes 等价但 O(16)；
                // 手工构造 parsed 无 channels 时回退扫 notes。
                usedChannels = if (parsed.channels.isNotEmpty() ||
                    parsed.notes.isEmpty()
                ) {
                    parsed.channels.mapTo(mutableSetOf()) { it.channel }
                } else {
                    parsed.notes.mapTo(mutableSetOf()) { it.channel }
                }
                // startAt<=0 = 读断点恢复（点播/上下首/歌单入口
                // 不再各自传参也不会丢断点）；显式 >0 以传入为准。
                val resumeAt = if (startAt != null && startAt.isFinite()) {
                    startAt
                } else {
                    library()?.resumePosition(track.id, duration) ?: 0.0
                }
                // autoplay 意图以完成时为准：加载中 pause/toggle/
                // stop/play 已同步改 pendingAutoplay/pendingForceZero。
                val (autoplayNow, forceZero) = synchronized(loadLock) {
                    val pair = pendingAutoplay to pendingForceZero
                    if (gen == loadGeneration.get()) {
                        pendingTrackId = null
                        pendingAutoplay = false
                        pendingForceZero = false
                    }
                    pair
                }
                val from = if (forceZero) {
                    0.0
                } else {
                    resumeAt.coerceIn(
                        0.0, maxOf(0.0, duration - 0.05),
                    )
                }
                // 加载中按过 stop：回开头并清该曲断点。
                if (forceZero) persistResume(track, 0.0, 0.0)
                setAnchor(from, playing = false)
                library()?.recordPlayed(track.id)
                val queueSnap = queueSnapshot()
                _state.update {
                    it.copy(
                        currentTrack = track,
                        currentDisplayTitle = displayTitleOf(track),
                        parsed = parsed,
                        isPlaying = false,
                        isPreparing = false,
                        duration = duration,
                        mutedChannels = emptySet(),
                        soloChannels = emptySet(),
                        channelUserVolumes = emptyMap(),
                        channelUserPans = emptyMap(),
                        abStart = null,
                        abEnd = null,
                        queue = queueSnap,
                        queueIndex = queueSnap.indexOfFirst { t ->
                            t.id == track.id
                        },
                        errorMessage = null,
                        failedTrackId = null,
                    )
                }
                if (autoplayNow) startLocked(fromPosition = from)
            } catch (e: Exception) {
                // 过期 load 的失败不报错、不动状态（新 load 接管）。
                if (gen != loadGeneration.get()) {
                    discardStaleLoad()
                    return@execute
                }
                clearPendingIfLatest(gen)
                // 切曲失败：旧渲染已停，状态必须清掉播放标记，
                // 否则界面还显示播放中、进度假走；保留旧曲目信息。
                setAnchor(settledPosition, playing = false)
                _state.update {
                    it.copy(
                        isPlaying = false,
                        isPreparing = false,
                        failedTrackId = track.id,
                    )
                }
                reportError("打开失败：${e.message ?: "未知错误"}")
            }
        }
    }

    // MARK: - 播放控制

    fun play() {
        // 手动播放接管意图，中断自动恢复标记作废。
        resumeOnFocusGain.set(false)
        // 加载中同步改 autoplay 意图：加载完直接播，
        // 不排队等 parse 完再补一脚（也避免与先排队的
        // pause 兜底任务顺序反转，靠意图序号判过期）。
        val duringLoad = synchronized(loadLock) {
            if (pendingTrackId != null) {
                pendingAutoplay = true
                pendingIntentSeq.incrementAndGet()
                true
            } else {
                false
            }
        }
        if (duringLoad) return
        controlExecutor.execute { playLocked() }
    }

    private fun playLocked() {
        val current = _state.value
        if (current.currentTrack == null || current.isPlaying) return
        if (current.parsed == null) {
            // 失败曲/无解析当前曲：重试 load，不做死钮。
            load(current.currentTrack, autoplay = true)
            return
        }
        val from = if (current.duration > 0 &&
            lastPosition >= current.duration - 0.1
        ) {
            0.0
        } else {
            lastPosition
        }
        startLocked(fromPosition = from)
    }

    fun pause(manual: Boolean = true) {
        // 只有预览在响时暂停键作用于预览保留进度
        if (gamePreviewActive && !_state.value.isPlaying &&
            pendingTrackId == null
        ) {
            pauseGamePreview()
            if (manual) resumeOnFocusGain.set(false)
            return
        }
        // 手动暂停清中断恢复标记：中断期间手动停了，
        // 焦点回来不许自动续播违背用户。中断自身暂停
        // 传 manual=false 保留恢复意图。
        if (manual) resumeOnFocusGain.set(false)
        // 加载中取消 autoplay：新曲加载完停在暂停态，不出声。
        var postTask: Pair<Int, Int>? = null
        synchronized(loadLock) {
            if (pendingTrackId != null) {
                pendingAutoplay = false
                postTask = loadGeneration.get() to
                    pendingIntentSeq.incrementAndGet()
            }
        }
        val task = postTask
        if (task != null) {
            // 兜底：意图登记与加载完成竞态时 autoplay 可能已启动，
            // 排队任务在代际+意图序号都未过期时补暂停；
            // 后来 play/toggle 改过意图则序号过期、任务丢弃，
            // 新选曲则代际过期、绝不误暂停新曲。
            controlExecutor.execute {
                if (task.first == loadGeneration.get() &&
                    task.second == pendingIntentSeq.get()
                ) {
                    pauseLocked()
                }
            }
            return
        }
        controlExecutor.execute { pauseLocked() }
    }

    fun togglePlay() {
        // 手动切换接管意图，中断恢复标记作废。
        resumeOnFocusGain.set(false)
        // 加载中翻转 autoplay 意图（原 autoplay 则取消，
        // 原暂停加载则改为加载完就播）。
        val duringLoad = synchronized(loadLock) {
            if (pendingTrackId != null) {
                pendingAutoplay = !pendingAutoplay
                pendingIntentSeq.incrementAndGet()
                true
            } else {
                false
            }
        }
        if (duringLoad) return
        // 在串行队列里判断：通知/耳机快速连点时队列外读状态
        // 会两次判成同一方向（重复播放/暂停失效）。
        controlExecutor.execute {
            if (_state.value.isPlaying) {
                pauseLocked()
            } else {
                playLocked()
            }
        }
    }

    /** 停止：暂停并回到开头（保留当前曲目，清断点）。 */
    fun stop() {
        resumeOnFocusGain.set(false)
        // 加载中：取消 autoplay 且加载完回开头清断点，
        // 不把 stop 的位置串到新曲、也不让新曲出声。
        var postTask: Pair<Int, Int>? = null
        synchronized(loadLock) {
            if (pendingTrackId != null) {
                pendingAutoplay = false
                pendingForceZero = true
                postTask = loadGeneration.get() to
                    pendingIntentSeq.incrementAndGet()
            }
        }
        val task = postTask
        if (task != null) {
            controlExecutor.execute {
                if (task.first == loadGeneration.get() &&
                    task.second == pendingIntentSeq.get()
                ) {
                    stopLocked()
                }
            }
            return
        }
        controlExecutor.execute { stopLocked() }
    }

    private fun stopLocked() {
        stopGamePreview()
        stopRenderOrReport()
        persistResume(_state.value.currentTrack, 0.0, 0.0)
        setAnchor(0.0, playing = false)
        _state.update {
            it.copy(isPlaying = false, isPreparing = false)
        }
        if (::appContext.isInitialized) {
            CorePlaybackService.refresh(appContext)
        }
    }

    /** 停止并清空当前曲目，关前台服务、放音频焦点。 */
    fun stopAndClear() {
        resumeOnFocusGain.set(false)
        // 同步作废待加载曲：parse 中的 load 完成后不许复活。
        invalidatePendingLoad()
        controlExecutor.execute { stopAndClearLocked() }
    }

    /**
     * 删当前曲专用：executor 内复检 currentTrack，
     * 期间用户已切到别的曲、或新 load 了同 id 时不误清。
     */
    private fun stopAndClearIfCurrent(id: String) {
        controlExecutor.execute {
            if (_state.value.currentTrack?.id == id) {
                stopAndClearLocked()
            }
        }
    }

    private fun stopAndClearLocked() {
        val settledPosition = positionNow()
        val previous = _state.value
        // 清空前落断点（删当前曲后从回收站恢复可续播）。
        persistResume(
            previous.currentTrack,
            settledPosition,
            previous.duration,
        )
        if (!stopRenderOrReport()) return
        cancelPreviewAndWait()
        synchronized(queueLock) { removedCurrentNext = null }
        setAnchor(0.0, playing = false)
        _state.update {
            it.copy(
                currentTrack = null,
                currentDisplayTitle = null,
                parsed = null,
                isPlaying = false,
                isPreparing = false,
                duration = 0.0,
                queueIndex = -1,
            )
        }
        if (::appContext.isInitialized) {
            CorePlaybackService.stop(appContext)
        }
        abandonAudioFocus()
    }

    // seek 合并：拖动每秒发几十次 seek，只保留最新目标，
    // 队列里积压的中间位置直接丢弃。请求带目标加载代际：
    // 意图属于发出时的曲目/待加载曲，期间切了新曲则过期
    // 丢弃，不把旧曲位置串到新曲、更不写新曲断点。
    private data class SeekRequest(
        val time: Double,
        val loadGen: Int,
        val targetTrackId: String?,
    )

    private val pendingSeek =
        java.util.concurrent.atomic.AtomicReference<SeekRequest?>(null)
    private val seekScheduled =
        java.util.concurrent.atomic.AtomicBoolean(false)

    fun seekTo(time: Double) {
        if (!time.isFinite()) return
        enqueueSeek(
            SeekRequest(time, loadGeneration.get(), effectiveCurrentId()),
        )
    }

    private fun enqueueSeek(request: SeekRequest) {
        pendingSeek.set(request)
        if (!seekScheduled.compareAndSet(false, true)) return
        controlExecutor.execute {
            try {
                while (true) {
                    val next = pendingSeek.getAndSet(null) ?: break
                    // 代际已变：这条 seek 是给上一首/已作废加载的，
                    // 丢弃（加载中发出的 seek 代际与待加载曲相同，
                    // 排在 load 后执行，正好作用于新曲）。
                    if (next.loadGen != loadGeneration.get()) continue
                    val current = _state.value
                    if (current.currentTrack == null) continue
                    // 加载失败等情况下当前曲不是 seek 的目标曲，
                    // 同样丢弃，不把新曲位置串回旧曲。
                    if (next.targetTrackId != null &&
                        current.currentTrack.id != next.targetTrackId
                    ) {
                        continue
                    }
                    val target = next.time.coerceIn(
                        0.0, maxOf(0.0, current.duration - 0.05),
                    )
                    val wasPlaying = current.isPlaying
                    // 停渲染 join 期间先冻结锚点，播放头不假走
                    setAnchor(positionNow(), playing = false)
                    if (!stopRenderOrReport()) {
                        pendingSeek.set(null)
                        break
                    }
                    setAnchor(target, playing = false)
                    dispatchPosition = target
                    persistResume(
                        current.currentTrack, target, current.duration,
                    )
                    _state.update { it.copy(isPlaying = false) }
                    if (wasPlaying) {
                        // startLocked 内 applyStateAt 做 chase 追赶
                        // （乐器/CC/弯音/踏板恢复 + 长音补触发）。
                        startLocked(fromPosition = target)
                    }
                    // 状态对象可能不变，锁屏/通知进度主动刷新一次。
                    if (::appContext.isInitialized) {
                        CorePlaybackService.refresh(appContext)
                    }
                }
            } finally {
                seekScheduled.set(false)
                // 合并重排保留原代际，不在重排时偷换目标曲。
                pendingSeek.get()?.let { enqueueSeek(it) }
            }
        }
    }

    /** 变速 0.5..1.5，播放中立即生效（锚点先结算不断跳）。 */
    // 入 controlExecutor 与 load/seek/pause 的锚点写串行，
    // 不在调用线程与加载完成竞态改锚点；拖动只保留最新值。
    private val pendingRate =
        java.util.concurrent.atomic.AtomicReference<Float?>(null)
    private val rateScheduled =
        java.util.concurrent.atomic.AtomicBoolean(false)

    fun setRate(newRate: Float) {
        if (!newRate.isFinite()) return
        pendingRate.set(newRate.coerceIn(0.5f, 1.5f))
        if (!rateScheduled.compareAndSet(false, true)) return
        controlExecutor.execute {
            try {
                while (true) {
                    val next = pendingRate.getAndSet(null) ?: break
                    applyRateLocked(next)
                }
            } finally {
                rateScheduled.set(false)
                pendingRate.get()?.let { setRate(it) }
            }
        }
    }

    private fun applyRateLocked(clamped: Float) {
        val settled = positionNow()
        rate = clamped
        if (anchor.playing) setAnchor(settled, playing = true)
        _state.update { it.copy(rate = clamped) }
        if (::appContext.isInitialized) {
            CorePlaybackService.refresh(appContext)
        }
    }

    /** [setRate] 别名，与旧引擎命名对齐。 */
    fun setSpeed(newRate: Float) = setRate(newRate)

    /** 档位循环：0.5→0.75→1→1.25→1.5→0.5（非档位跳下一更高档）。 */
    fun cycleSpeed() {
        // 在 executor 内按最新 rate 算下一档，连点不读旧值原地打转。
        controlExecutor.execute {
            val current = if (rate.isFinite()) rate else 1.0f
            applyRateLocked(
                speeds.firstOrNull { it > current + 0.001f } ?: speeds[0],
            )
        }
    }

    /** 移调 -12..12（鼓通道不移），持久化；播放中停旧音补新音。 */
    fun setTranspose(semitones: Int) {
        val clamped = semitones.coerceIn(-12, 12)
        if (clamped == transpose &&
            clamped == _state.value.transpose
        ) {
            return
        }
        // 内部变量与 state 同步更新：排队 op 被停渲染清掉时
        // 也不留 state 新、内部旧的移调分叉（下次播放按旧音高）。
        transpose = clamped
        _state.update { it.copy(transpose = clamped) }
        if (::appContext.isInitialized) {
            prefs().edit().putInt(PREF_TRANSPOSE, clamped).apply()
        }
        controlExecutor.execute {
            postSynthOp {
                // soundsOff 全通道清旧音（不按音高关），内部变量
                // 已先行切换也不会留粘音；再按新移调补触发长音。
                for (channel in 0 until 16) {
                    if (channel == 9) continue
                    soundsOffRouted(channel)
                    // 计数表按移调后音高索引：旧移调计数作废，
                    // 补触发按新音高重新计数；鼓通道未停声
                    // 计数与声部原样保留，也不重复补触发。
                    clearHoldCounts(channel)
                }
                val parsed = _state.value.parsed
                if (_state.value.isPlaying && parsed != null) {
                    retriggerActiveNotes(
                        parsed, dispatchPosition, excludeDrums = true,
                    )
                }
            }
        }
    }

    /** 主音量 0.05..1，持久化；两模式都立即作用于正在响的长音。
     *  落盘节流 250ms + 尾值延迟补写，拖动不逐帧写 prefs。 */
    fun setMasterVolume(volume: Float) {
        if (!volume.isFinite()) return
        val clamped = volume.coerceIn(MIN_VOLUME, 1f)
        masterVolume = clamped
        _state.update { it.copy(masterVolume = clamped) }
        if (::appContext.isInitialized) {
            val now = android.os.SystemClock.elapsedRealtime()
            if (now - masterVolumePersistMs >= 250L) {
                masterVolumePersistMs = now
                prefs().edit()
                    .putFloat(PREF_MASTER_VOLUME, clamped).apply()
            } else if (masterVolumePersistScheduled
                    .compareAndSet(false, true)
            ) {
                controlExecutor.execute {
                    try {
                        Thread.sleep(260L)
                    } catch (_: InterruptedException) {
                        Thread.currentThread().interrupt()
                    }
                    masterVolumePersistScheduled.set(false)
                    masterVolumePersistMs =
                        android.os.SystemClock.elapsedRealtime()
                    if (::appContext.isInitialized) {
                        prefs().edit().putFloat(
                            PREF_MASTER_VOLUME, masterVolume,
                        ).apply()
                    }
                }
            }
        }
        if (!masterVolumeScheduled.compareAndSet(false, true)) return
        controlExecutor.execute {
            masterVolumeScheduled.set(false)
            postSynthOp { refreshAllChannelVolumes() }
        }
    }

    /** AB 循环：以当前进度设 A 点（B<=A 时清掉 B）。 */
    fun setAbStart() {
        val pos = positionNow()
        abStart = pos
        if (abEnd != null && abEnd!! <= pos) abEnd = null
        _state.update { it.copy(abStart = abStart, abEnd = abEnd) }
    }

    /** AB 循环：以当前进度设 B 点（须大于 A+0.2，否则忽略）。 */
    fun setAbEnd() {
        val pos = positionNow()
        val start = abStart
        if (start == null || pos <= start + 0.2) return
        abEnd = pos
        _state.update { it.copy(abEnd = pos) }
    }

    /** 直接指定 AB 区间；任一为 null 或 end<=start 时清除。 */
    fun setAbLoop(start: Double?, end: Double?) {
        if (start == null || end == null || !start.isFinite() ||
            !end.isFinite() || end <= start + 0.2
        ) {
            clearAb()
            return
        }
        abStart = start.coerceAtLeast(0.0)
        abEnd = end
        _state.update { it.copy(abStart = abStart, abEnd = abEnd) }
    }

    fun clearAb() {
        abStart = null
        abEnd = null
        _state.update { it.copy(abStart = null, abEnd = null) }
    }

    /** 睡眠定时：minutes 为 null 关闭；到时暂停并保留进度。 */
    fun setSleepTimer(minutes: Int?) {
        val safe = minutes?.coerceIn(1, 24 * 60)
        sleepRemaining = safe?.let { it * 60.0 }
        _state.update { it.copy(sleepMinutes = safe) }
    }

    /** 循环三态切换：列表 → 单曲 → 随机 → 列表，持久化。 */
    /** 练习提速开关（旧键 practice_speed_up 持久化）。 */
    fun setPracticeSpeedUp(enabled: Boolean) {
        practiceSpeedUp = enabled
        _state.update { it.copy(practiceSpeedUp = enabled) }
        if (::appContext.isInitialized) {
            prefs().edit().putBoolean(PREF_PRACTICE, enabled).apply()
        }
    }

    fun cycleRepeatMode() {
        setRepeatMode(
            when (repeatMode) {
                RepeatMode.LIST -> RepeatMode.ONE
                RepeatMode.ONE -> RepeatMode.SHUFFLE
                RepeatMode.SHUFFLE -> RepeatMode.LIST
            },
        )
    }

    fun setRepeatMode(mode: RepeatMode) {
        repeatMode = mode
        _state.update { it.copy(repeatMode = mode) }
        if (::appContext.isInitialized) {
            prefs().edit().putString(PREF_REPEAT_MODE, mode.name).apply()
        }
    }

    /**
     * 手动下一首：传真实播放意图（正在播或加载完
     * 自动播），暂停态切歌保持暂停、不擅自开播。
     * 只有自然播完的自动续播才无条件 autoplay
     * （handleFinishedLocked）。
     */
    fun next() {
        val autoplay = _state.value.isPlaying || pendingAutoplay
        if (repeatMode == RepeatMode.SHUFFLE) {
            playRandom(autoplay = autoplay)
        } else {
            playAdjacent(offset = 1, autoplay = autoplay)
        }
    }

    /**
     * 手动上一首：同 iOS，当前曲已播 >3 秒先回
     * 曲首（seek 保留播/暂停态），否则切上一首
     * 并传真实意图。加载中不回曲首：positionNow
     * 还是旧曲位置，seek 会串到待加载曲，此时
     * 直接按待加载曲算上一首。
     */
    fun previous() {
        if (pendingTrackId == null &&
            _state.value.currentTrack != null &&
            positionNow() > 3.0
        ) {
            seekTo(0.0)
            return
        }
        val autoplay = _state.value.isPlaying || pendingAutoplay
        playAdjacent(offset = -1, autoplay = autoplay)
    }

    private fun playAdjacent(
        offset: Int,
        autoplay: Boolean,
        resume: Boolean = true,
    ) {
        val tracks = queueSnapshot()
        if (tracks.isEmpty()) return
        // 以待加载曲算下标：连点 next 逐首前进，不重复同一首。
        val baseId = effectiveCurrentId()
        val currentIndex = tracks.indexOfFirst { it.id == baseId }
        // 当前曲已被移出队列：优先跳移出时记下的原下一首，
        // 不按失效下标猜、也不从队首重来。
        val rememberedIndex = if (offset > 0 && currentIndex < 0) {
            synchronized(queueLock) {
                val remembered = removedCurrentNext
                if (remembered != null && remembered.first == baseId) {
                    val idx = tracks.indexOfFirst {
                        it.id == remembered.second
                    }
                    if (idx >= 0) removedCurrentNext = null
                    idx
                } else {
                    -1
                }
            }
        } else {
            -1
        }
        val nextIndex = when {
            rememberedIndex >= 0 -> rememberedIndex
            currentIndex < 0 ->
                if (offset >= 0) 0 else tracks.size - 1
            else -> (currentIndex + offset + tracks.size) % tracks.size
        }
        // 用户上下首读断点、按真实意图播/暂停；
        // 自动连播从头且保留该曲旧断点。
        if (resume) {
            load(track = tracks[nextIndex], autoplay = autoplay)
        } else {
            loadFromStart(tracks[nextIndex], autoplay = autoplay)
        }
    }

    /** 随机下一首（尽量不与当前/待加载曲重复）。 */
    private fun playRandom(
        autoplay: Boolean,
        resume: Boolean = true,
    ) {
        val tracks = queueSnapshot()
        if (tracks.isEmpty()) return
        val baseId = effectiveCurrentId()
        val candidates = tracks.filter { it.id != baseId }
        val pick = (if (candidates.isEmpty()) tracks else candidates)
            .random()
        if (resume) load(track = pick, autoplay = autoplay)
        else loadFromStart(pick, autoplay = autoplay)
    }

    // MARK: - 通道混音（静音/solo/音量/声像）

    /** M 静音开关（与 solo 统一走 isAudible，不两套状态）。 */
    fun setChannelMuted(channel: Int, muted: Boolean) {
        if (channel !in 0..15) return
        // 掩码与 state 同步更新（同移调/主音量口径）：control
        // 队列被 load/停渲染堵住时，静音也立即过滤新派发，
        // 不等排队；只有补声/停声 op 入队
        val wasAudible = isAudible(channel)
        mutedChannels = if (muted) {
            mutedChannels + channel
        } else {
            mutedChannels - channel
        }
        refreshAudibleMask()
        _state.update { it.copy(mutedChannels = mutedChannels) }
        controlExecutor.execute {
            refreshChannelAudibility(channel, wasAudible)
        }
    }

    /** [setChannelMuted] 别名，与旧引擎命名对齐（enabled=false 即静音）。 */
    fun setChannel(channel: Int, enabled: Boolean) =
        setChannelMuted(channel, muted = !enabled)

    /** S 独奏开关：有 solo 时只有 solo 通道出声。 */
    fun setSolo(channel: Int, solo: Boolean) {
        if (channel !in 0..15) return
        val before = (0 until 16).map { isAudible(it) }
        soloChannels = if (solo) {
            soloChannels + channel
        } else {
            soloChannels - channel
        }
        refreshAudibleMask()
        _state.update { it.copy(soloChannels = soloChannels) }
        controlExecutor.execute {
            for (ch in 0 until 16) {
                refreshChannelAudibility(ch, before[ch])
            }
        }
    }

    /** 全部取消静音与独奏，恢复出声的通道补状态+补触发长音。 */
    fun clearMuteSolo() {
        val before = (0 until 16).map { isAudible(it) }
        mutedChannels = emptySet()
        soloChannels = emptySet()
        refreshAudibleMask()
        _state.update {
            it.copy(mutedChannels = emptySet(), soloChannels = emptySet())
        }
        controlExecutor.execute {
            for (ch in 0 until 16) {
                refreshChannelAudibility(ch, before[ch])
            }
        }
    }

    /** 每轨用户音量 0.05..1，立即作用于正在响的长音。 */
    fun setChannelVolume(channel: Int, volume: Float) {
        if (channel !in 0..15 || !volume.isFinite()) return
        val clamped = volume.coerceIn(MIN_VOLUME, 1f)
        userVolumes = userVolumes.copyOf().also { it[channel] = clamped }
        _state.update {
            it.copy(
                channelUserVolumes = it.channelUserVolumes +
                    (channel to clamped),
            )
        }
        if (!channelVolumeScheduled[channel].compareAndSet(false, true)) {
            return
        }
        controlExecutor.execute {
            channelVolumeScheduled[channel].set(false)
            postSynthOp { refreshChannelVolume(channel) }
        }
    }

    /** 每轨用户声像 -1..1（叠加曲目 CC10），立即作用于长音。 */
    fun setChannelPan(channel: Int, pan: Float) {
        if (channel !in 0..15 || !pan.isFinite()) return
        val clamped = pan.coerceIn(-1f, 1f)
        userPans = userPans.copyOf().also { it[channel] = clamped }
        _state.update {
            it.copy(
                channelUserPans = it.channelUserPans + (channel to clamped),
            )
        }
        if (!channelPanScheduled[channel].compareAndSet(false, true)) {
            return
        }
        controlExecutor.execute {
            channelPanScheduled[channel].set(false)
            postSynthOp { refreshChannelPan(channel) }
        }
    }

    /** 有效声像：曲目 CC10 跟踪值 + 用户 Pan 偏移。 */
    private fun effectivePan(channel: Int): Float {
        val pan = channelPans[channel] + userPans[channel]
        return if (pan.isFinite()) pan.coerceIn(-1f, 1f) else 0f
    }

    /** 有效声像 → CC10 值 0..127（64=中）。 */
    private fun panCcValue(channel: Int): Int =
        ((effectivePan(channel) + 1f) * 63.5f).roundToInt()
            .coerceIn(0, 127)

    /** CC7 原始值按用户音量×主音量×duck×弱音踏板缩放送 SF2。 */
    private fun scaledVolumeValue(channel: Int, rawValue: Int): Int {
        val scaled = rawValue * userVolumes[channel] * masterVolume *
            duckFactor * softPedalFactor(channel)
        return if (scaled.isFinite()) {
            scaled.roundToInt().coerceIn(0, 127)
        } else {
            0
        }
    }

    /** CC67 弱音踏板增益因子（una corda 近似减半）。 */
    private fun softPedalFactor(channel: Int): Float =
        if (channelSoftPedals[channel]) 0.5f else 1f

    /**
     * 音符盒通道有效增益：(CC7/127)^1.6×(CC11/127)^1.6×
     * 用户音量×主音量×duck×弱音因子，与 iOS applyChannelGain
     * 同曲线（旧版线性×钳 2.0，低音量通道过响、动态压扁，
     * 且通道增益可达 1.5 把合并音顶进饱和）。钳 0..1。
     */
    private fun effectiveNoteBlockGain(channel: Int): Float {
        val gain = channelVolumeCurves[channel] *
            channelExpressionCurves[channel] * userVolumes[channel] *
            masterVolume * duckFactor * softPedalFactor(channel)
        return if (gain.isFinite()) gain.coerceIn(0f, 1f) else 0f
    }

    private fun refreshChannelVolume(channel: Int) {
        if (useSf2()) {
            val raw = (channelVolumes[channel] * 127f).roundToInt()
            NativeSynth.control(
                fontHandle, channel, 7, scaledVolumeValue(channel, raw),
            )
        } else if (noteBlockHandle != 0L) {
            sendNoteBlockGain(channel)
        }
    }

    private fun refreshChannelPan(channel: Int) {
        if (useSf2()) {
            NativeSynth.control(fontHandle, channel, 10, panCcValue(channel))
        } else if (noteBlockHandle != 0L) {
            sendNoteBlockPan(channel)
        }
    }

    /** 全部通道刷新音量（主音量与焦点 duck 共用）。 */
    private fun refreshAllChannelVolumes() {
        for (channel in 0 until 16) refreshChannelVolume(channel)
    }

    /** 停掉某通道正在响的音（按当前发声模式路由）。 */
    private fun soundsOffRouted(channel: Int) {
        if (useSf2()) {
            NativeSynth.soundsOff(fontHandle, channel)
        } else if (noteBlockHandle != 0L) {
            NoteBlockSynth.soundsOff(noteBlockHandle, channel)
        }
    }

    /** 通道出声状态变化后同步合成器：变哑立即停声，变响补状态+长音。 */
    private fun refreshChannelAudibility(channel: Int, wasAudible: Boolean) {
        val nowAudible = isAudible(channel)
        if (wasAudible == nowAudible) return
        postSynthOp {
            // op 在渲染线程执行时取派发前沿，不用捕获时
            // 的可听位置（旧位置 chase 会覆盖已派发的
            // 抬踏板、补触发已结束的音 -> 延音粘连）
            val position = dispatchPosition
            if (!nowAudible) {
                soundsOffRouted(channel)
                // 静音期事件不计数：清表防取消静音后旧计数
                // 把新长音的 noteOff 扣住不释放。
                clearHoldCounts(channel)
                return@postSynthOp
            }
            if (!_state.value.isPlaying) return@postSynthOp
            val parsed = _state.value.parsed ?: return@postSynthOp
            applyChannelStateAt(parsed, channel, position)
            retriggerActiveNotes(parsed, position, onlyChannel = channel)
            captureSostenutoIfDown(channel)
        }
    }

    // 补触发合并条目：best 为同键力度最大音，gainCount 为
    // 与 best 同力度的重复数（增益相加封顶 8），totalCount
    // 为同键活跃音总数（noteOff 计数配对用），ringing 为
    // 踏板延音恢复音（触发后立即 noteOff 交踏板扣留）。
    private class RetriggerEntry(
        var note: CoreNote,
        var gainCount: Int,
        var totalCount: Int,
        val ringing: Boolean,
    )

    /**
     * 补触发 position 处可听长音（seek chase/移调/取消静音/
     * 渲染失败回退共用）：封顶 96 + Kestrel 合并（与 iOS
     * retriggerActiveNotes 同口径，192/64 声部留一半给落点
     * 后事件流；黑 MIDI 落点数千活跃音逐个触发只会把声部
     * 池挤光且只有最后一批活下来）。同通道同音高同力度
     * 合并增益相加，其余同音高留力度最大；按力度降序取
     * 前 96。踏板踩着时额外恢复踏板踩下后已结束、仍应
     * 延音的音（触发后立即 noteOff，native/TSF 踏板扣留，
     * 抬踏板统一释放）。[countHolds]=false 仅渲染失败回退
     * 用（计数表仍代表原保持数，不重复计数）。
     */
    private fun retriggerActiveNotes(
        parsed: CoreParsed,
        position: Double,
        onlyChannel: Int = -1,
        excludeDrums: Boolean = false,
        countHolds: Boolean = true,
    ) {
        if (position <= 0) return
        val byKey = LinkedHashMap<Int, RetriggerEntry>()
        fun offer(note: CoreNote, ringing: Boolean) {
            if (!isAudible(note.channel)) return
            if (onlyChannel >= 0 && note.channel != onlyChannel) return
            if (excludeDrums && note.channel == 9) return
            if (note.start >= position) return
            // 已被 CC120/CC123 全停的长音不复活（取消静音
            // 补触发路径；seek 时该标记已清，见 applyStateAt）
            if (note.start < channelAllOffAt[note.channel]) return
            val key = note.channel * 128 + note.pitch.coerceIn(0, 127)
            val existing = byKey[key]
            if (existing == null) {
                byKey[key] = RetriggerEntry(note, 1, 1, ringing)
                return
            }
            if (ringing != existing.ringing) {
                // 同音高已有活跃音时延音恢复音跳过（声部已在
                // 响，重复触发只会重起包络）；活跃音后到则
                // 顶替延音条目并继承总数。
                if (ringing) return
                // 延音音的 noteOff 已过去不计数，只计活跃音本身
                byKey[key] = RetriggerEntry(note, 1, 1, false)
                return
            }
            existing.totalCount += 1
            when {
                note.velocity == existing.note.velocity ->
                    existing.gainCount += 1
                note.velocity > existing.note.velocity -> {
                    existing.note = note
                    existing.gainCount = 1
                }
            }
        }
        for (note in activeNotesAt(parsed, position)) offer(note, false)
        // seek 延音恢复：踏板踩下之后结束的音本应仍在延音，
        // 旧版只补活跃音，seek 进踏板段落延音整片消失。
        val pedalChannels = (0 until 16).filter {
            channelPedals[it] && (onlyChannel < 0 || it == onlyChannel) &&
                !(excludeDrums && it == 9)
        }
        if (pedalChannels.isNotEmpty()) {
            val sinceByChannel = pedalChannels.associateWith {
                pedalDownSince(parsed, it, position)
            }
            val notes = parsed.notes
            // notes 按 start 升序：从 position 前向后扫，
            // 只看近 8 秒内结束的（更早的延音听感已衰减完，
            // 且扫描量封顶防黑 MIDI 落点卡渲染线程）。
            var hi = notes.size
            var lo = 0
            while (lo < hi) {
                val mid = (lo + hi) ushr 1
                if (notes[mid].start < position) lo = mid + 1
                else hi = mid
            }
            var scanned = 0
            var i = lo - 1
            while (i >= 0 && scanned < 50_000) {
                val note = notes[i]
                if (note.start < position - 8.0 - maxNoteDuration) break
                scanned += 1
                i -= 1
                if (note.channel !in pedalChannels) continue
                if (note.end > position || note.end <= position - 8.0) {
                    continue
                }
                val since = sinceByChannel[note.channel]
                if (since != null && note.end <= since) continue
                offer(note, ringing = true)
            }
        }
        val selected = byKey.values
            .sortedWith(
                compareBy<RetriggerEntry> { it.ringing }
                    .thenByDescending { it.note.velocity },
            )
            .take(96)
        for (entry in selected) {
            val note = entry.note
            val shifted = shiftedPitch(note.channel, note.pitch)
            if (shifted < 0) continue
            if (countHolds) {
                // 已在响（取消静音 op 与事件派发竞态下事件
                // 先触发）不重复触发/计数，防双响+计数多一
                // 导致 noteOff 扣住不释放。
                val existingHold =
                    noteHoldCounts[note.channel * 128 + shifted]
                if (!entry.ringing && existingHold > 0) {
                    // 声音已在响不重触发，但计数补齐到活跃
                    // 总数，noteOff 配对不提前释放。
                    if (entry.totalCount > existingHold) {
                        noteHoldCounts[note.channel * 128 + shifted] =
                            entry.totalCount
                    }
                    continue
                }
                // 延音恢复只占一个声部且立即释放，计数只加 1
                // （重复延音音的 noteOff 早已过去，不能按总数
                // 计数否则扣住永不释放）
                noteHoldCounts[note.channel * 128 + shifted] +=
                    if (entry.ringing) 1 else entry.totalCount
            }
            triggerNote(note, entry.gainCount)
            if (entry.ringing) {
                // 立即释放交踏板扣留；计数同步递减归零转发，
                // 抬踏板时 native/TSF 统一释放延音。
                if (countHolds) {
                    if (noteOffCounted(note.channel, shifted)) {
                        routeNoteOff(note.channel, shifted)
                    }
                } else {
                    routeNoteOff(note.channel, shifted)
                }
            }
        }
    }

    /**
     * 当前踏板踩下区间的起始时刻（position 前最近一次
     * CC64>=64 且其后无抬起/重置的连续区间起点）；向后
     * 扫描封顶 20 万事件，超限返回 null（延音恢复退化为
     * 只按近 8 秒窗口，注明为近似）。
     */
    private fun pedalDownSince(
        parsed: CoreParsed,
        channel: Int,
        position: Double,
    ): Double? {
        val events = parsed.events
        var index = eventIndexAt(parsed, position) - 1
        var since: Double? = null
        var scanned = 0
        while (index >= 0 && scanned < 200_000) {
            val event = events[index]
            index -= 1
            scanned += 1
            if (event.channel != channel || event.kind != 0xB0) continue
            when (event.data1) {
                64 -> if (event.data2 >= 64) {
                    since = event.time
                } else {
                    return since
                }
                121 -> return since
            }
        }
        return since
    }

    /** 按当前模式触发一个音符（补触发用，[count] 为合并重复数）。 */
    private fun triggerNote(note: CoreNote, count: Int = 1) {
        if (useSf2()) {
            val shifted = shiftedPitch(note.channel, note.pitch)
            if (shifted >= 0) {
                NativeSynth.noteOn(
                    fontHandle, note.channel, shifted,
                    mergedSf2Velocity(note.velocity, count),
                )
            }
        } else {
            noteBlockNoteOn(
                note.channel, note.pitch, note.velocity,
                gainMultiplier = minOf(count, 8).toFloat(),
            )
        }
    }

    /**
     * SF2 合并等效力度：无逐音增益接口，按力度曲线
     * (v/127)^1.35 换算 v'=v*count^(1/1.35) 使振幅约乘
     * 重复数（封顶 8 倍）；v 已 127 时无余量，只省声部。
     */
    private fun mergedSf2Velocity(velocity: Int, count: Int): Int {
        val base = velocity.coerceIn(1, 127)
        if (count <= 1) return base
        val scaled = base *
            minOf(count, 8).toDouble().pow(1.0 / 1.35)
        return scaled.roundToInt().coerceIn(1, 127)
    }

    /** 清计数表（单通道或全部），含 sostenuto 捕获/扣留。 */
    private fun clearHoldCounts(channel: Int = -1) {
        if (channel in 0..15) {
            val base = channel * 128
            noteHoldCounts.fill(0, base, base + 128)
            sostenutoCaptured.fill(false, base, base + 128)
            sostenutoPendingRelease.fill(false, base, base + 128)
        } else {
            noteHoldCounts.fill(0)
            sostenutoCaptured.fill(false)
            sostenutoPendingRelease.fill(false)
        }
    }

    /**
     * noteOff 计数配对：递减保持数，归零才返回 true 转发
     * 真正释放；计数已 0（丢弃音的 noteOff/重复 noteOff）
     * 返回 false 抑制，不误杀同音高长音。sostenuto 捕获
     * 且仍踩着时扣留，抬起时统一释放。
     */
    private fun noteOffCounted(channel: Int, shiftedPitch: Int): Boolean {
        val index = channel * 128 + shiftedPitch
        val count = noteHoldCounts[index]
        if (count <= 0) return false
        noteHoldCounts[index] = count - 1
        if (count > 1) return false
        if (channelSostenuto[channel] && sostenutoCaptured[index]) {
            sostenutoPendingRelease[index] = true
            return false
        }
        return true
    }

    /** 直接向当前模式合成器转发一个 noteOff（移调后音高）。 */
    private fun routeNoteOff(channel: Int, shiftedPitch: Int) {
        if (useSf2()) {
            NativeSynth.noteOff(fontHandle, channel, shiftedPitch)
        } else if (noteBlockHandle != 0L) {
            NoteBlockSynth.noteOff(noteBlockHandle, channel, shiftedPitch)
        }
    }

    /** CC66 踩下/补触发后快照当前保持音高为 sostenuto 捕获集。 */
    private fun captureSostenutoIfDown(channel: Int) {
        if (!channelSostenuto[channel]) return
        val base = channel * 128
        for (pitch in 0 until 128) {
            if (noteHoldCounts[base + pitch] > 0) {
                sostenutoCaptured[base + pitch] = true
            }
        }
    }

    /** sostenuto 抬起/CC121：释放全部扣留音并清捕获集。 */
    private fun flushSostenutoPending(channel: Int) {
        val base = channel * 128
        for (pitch in 0 until 128) {
            if (sostenutoPendingRelease[base + pitch]) {
                sostenutoPendingRelease[base + pitch] = false
                routeNoteOff(channel, pitch)
            }
            sostenutoCaptured[base + pitch] = false
        }
    }

    /**
     * 移调后的音高（鼓通道原样）；越界返回 -1 表示丢弃该音，
     * 不钳到 0/127——钳制会把多个高音叠成同一极端音高且
     * noteOff 互相误关。Int 哨兵免热路径 Int? 装箱。
     */
    private fun shiftedPitch(channel: Int, pitch: Int): Int {
        val shifted = if (channel == 9) pitch else pitch + transpose
        return if (shifted in 0..127) shifted else -1
    }

    /**
     * 音符盒发声：按通道当前 program 映射乐器（鼓按音高分鼓件）。
     * [gainMultiplier] 为 Kestrel 合并倍率（重复数，封顶 8）：
     * 只乘本声部增益，channelGain 仍传未乘值，sentNoteBlockGain
     * 跟踪与同通道已有长音都不被污染（native 侧倍率进 baseAmp）。
     */
    private fun noteBlockNoteOn(
        channel: Int,
        pitch: Int,
        velocity: Int,
        gainMultiplier: Float = 1f,
        // 试听借道参数：乐器/增益/声像/弯音可显式指定且
        // 不移调、不改跟踪与已发送缓存（鼓试听借旋律通道
        // 也发鼓音色，见 auditionNoteOn）。
        instrumentOverride: Int = -1,
        applyTranspose: Boolean = true,
        gainOverride: Float = Float.NaN,
        panOverride: Float = Float.NaN,
        bendOverride: Float = Float.NaN,
        syncChannelState: Boolean = true,
    ) {
        if (noteBlockHandle == 0L) return
        val shifted = if (applyTranspose) {
            shiftedPitch(channel, pitch)
        } else {
            pitch.coerceIn(0, 127)
        }
        if (shifted < 0) return
        // 同步通道增益/声像/弯音（已有长音跟随最新值）：
        // 与已发送值相同则跳过 JNI，静音期跟踪值会在此
        // 被差值检出并补发。试听借道不走同步，免污染
        // 借用通道的长音与已发送缓存。
        val gain = if (gainOverride.isFinite()) {
            gainOverride.coerceIn(0f, 1f)
        } else {
            effectiveNoteBlockGain(channel)
        }
        val pan = if (panOverride.isFinite()) {
            panOverride.coerceIn(-1f, 1f)
        } else {
            effectivePan(channel)
        }
        val bend = if (bendOverride.isFinite()) {
            bendOverride
        } else {
            channelBends[channel]
        }
        if (syncChannelState) {
            if (gain != sentNoteBlockGain[channel]) {
                NoteBlockSynth.setChannelGain(
                    noteBlockHandle, channel, gain,
                )
                sentNoteBlockGain[channel] = gain
            }
            if (pan != sentNoteBlockPan[channel]) {
                NoteBlockSynth.setChannelPan(
                    noteBlockHandle, channel, pan,
                )
                sentNoteBlockPan[channel] = pan
            }
            if (bend != sentNoteBlockBend[channel]) {
                NoteBlockSynth.setChannelBend(
                    noteBlockHandle, channel, bend,
                )
                sentNoteBlockBend[channel] = bend
            }
        }
        val instrument = when {
            instrumentOverride >= 0 -> instrumentOverride
            channel == 9 ->
                NoteBlockMapping.drumInstrumentForPitch(pitch)
            else -> NoteBlockMapping.instrumentForProgram(
                channelPrograms[channel],
            )
        }
        if (gainMultiplier > 1f) {
            NoteBlockSynth.noteOnMerged(
                noteBlockHandle, channel, instrument, shifted,
                velocity.coerceIn(1, 127), gain, pan, bend,
                gainMultiplier.coerceIn(1f, 8f),
            )
        } else {
            NoteBlockSynth.noteOn(
                noteBlockHandle, channel, instrument, shifted,
                velocity.coerceIn(1, 127), gain, pan, bend,
            )
        }
    }

    // MARK: - 音色模式与 SF2 音色库

    /**
     * 切换全局音色（音符盒/真实乐器），保持播放位置与状态，持久化。
     * 切真实乐器时音色库加载失败按回退链处理（见 ensureFontLocked），
     * 最终退音符盒并报错，不哑、不崩。
     */
    fun setSoundMode(mode: SoundMode) {
        controlExecutor.execute {
            if (mode == soundMode) return@execute
            val wasPlaying = _state.value.isPlaying
            val position = positionNow()
            if (wasPlaying && !stopRenderOrReport()) return@execute
            if (!cancelPreviewAndWait()) {
                // 同 load：落锚点+暂停态，不留假播放。
                setAnchor(position, playing = false)
                _state.update { it.copy(isPlaying = false) }
                reportError("试听未结束，播放引擎忙，请稍后再切音色")
                return@execute
            }
            soundMode = mode
            if (mode == SoundMode.REAL) sf2RenderFailed = false
            _state.update { it.copy(soundMode = mode, isPlaying = false) }
            if (::appContext.isInitialized) {
                prefs().edit().putString(PREF_SOUND_MODE, mode.name).apply()
            }
            if (mode == SoundMode.REAL) {
                _state.update { it.copy(soundFontLoading = true) }
                ensureFontLocked()
                _state.update { it.copy(soundFontLoading = false) }
            }
            updateRenderSnapshot()
            if (wasPlaying) {
                startLocked(fromPosition = position)
            }
        }
    }

    /**
     * 选用音色库作全局 SF2 并切到真实乐器模式：加载成功才切换
     * （失败走回退链：随包 TimGM6mb → 音符盒，并报错说明），
     * 播放中短暂停一次换路由、保持位置。
     */
    fun selectSoundFont(entry: SoundFontEntry) {
        controlExecutor.execute {
            val wasPlaying = _state.value.isPlaying
            val position = positionNow()
            if (wasPlaying && !stopRenderOrReport()) return@execute
            if (!cancelPreviewAndWait()) {
                setAnchor(position, playing = false)
                _state.update { it.copy(isPlaying = false) }
                reportError("试听未结束，播放引擎忙，请稍后再切音色库")
                return@execute
            }
            selectedFont = entry
            soundMode = SoundMode.REAL
            sf2RenderFailed = false
            _state.update {
                it.copy(
                    soundMode = SoundMode.REAL,
                    soundFontId = entry.id,
                    soundFontName = entry.name,
                    soundFontLoading = true,
                    isPlaying = false,
                )
            }
            if (::appContext.isInitialized) {
                prefs().edit()
                    .putString(PREF_SOUND_MODE, SoundMode.REAL.name)
                    .putString(PREF_SOUNDFONT, entry.id)
                    .apply()
            }
            ensureFontLocked()
            _state.update { it.copy(soundFontLoading = false) }
            updateRenderSnapshot()
            if (wasPlaying) {
                startLocked(fromPosition = position)
            }
        }
    }

    /**
     * 确保 SF2 句柄就绪（control 线程、渲染与试听已停时调用）。
     * 回退链：选中库 → 随包 TimGM6mb → 音符盒模式。
     * 返回 true = SF2 可用；false = 已退音符盒（状态/持久化已同步）。
     */
    private fun ensureFontLocked(): Boolean {
        val selected = selectedFont ?: soundFontStore.fallbackEntry()
            .also { selectedFont = it }
        if (fontHandle != 0L && loadedFontId == selected.id) return true
        val failure = try {
            installFontHandle(selected, loadFontHandle(selected))
            return true
        } catch (e: Exception) {
            e
        }
        // 选中库失败：先退随包 TimGM6mb（除非失败的正是它）。
        val fallback = soundFontStore.fallbackEntry()
        if (selected.id != fallback.id) {
            try {
                installFontHandle(fallback, loadFontHandle(fallback))
                selectedFont = fallback
                if (::appContext.isInitialized) {
                    prefs().edit().putString(PREF_SOUNDFONT, fallback.id)
                        .apply()
                }
                _state.update {
                    it.copy(
                        soundFontId = fallback.id,
                        soundFontName = fallback.name,
                    )
                }
                reportError(
                    "音色库「${selected.shortName}」不可用，已回退随包 " +
                        "TimGM6mb：${failure.message ?: "文件损坏或不兼容"}",
                )
                return true
            } catch (_: Exception) {
                // 随包库也失败，落到音符盒
            }
        }
        soundMode = SoundMode.NOTEBLOCK
        updateRenderSnapshot()
        if (::appContext.isInitialized) {
            prefs().edit()
                .putString(PREF_SOUND_MODE, SoundMode.NOTEBLOCK.name)
                .apply()
        }
        _state.update { it.copy(soundMode = SoundMode.NOTEBLOCK) }
        reportError(
            "音色库「${selected.shortName}」加载失败，已退回音符盒：" +
                (failure.message ?: "文件损坏或不兼容"),
        )
        return false
    }

    /** 装上新句柄并释放旧句柄（预热未完时延后 destroy 防 UAF）。 */
    private fun installFontHandle(entry: SoundFontEntry, handle: Long) {
        val old = fontHandle
        fontHandle = handle
        loadedFontId = entry.id
        updateRenderSnapshot()
        if (old != 0L && old != handle) {
            val future = prewarmFuture
            if (future == null || future.isDone) {
                NativeSynth.destroy(old)
            } else {
                // 排进预热单线程池：必然在该库预热之后执行。
                prewarmExecutor.execute { NativeSynth.destroy(old) }
            }
        }
    }

    private fun updateRenderSnapshot() {
        // 只渲染当前发声模式一路：旧版恒传双句柄，音符盒
        // 模式下 SF2、SF2 模式下音符盒每块空转渲染
        // （renderMix 双合成器恒渲染）。模式切换/回退/
        // 句柄变化处都须刷新本快照。
        if (useSf2()) {
            renderFontHandles = longArrayOf(fontHandle)
            renderNoteBlockHandle = 0L
        } else {
            renderFontHandles = emptyFontHandles
            renderNoteBlockHandle = noteBlockHandle
        }
    }

    private fun ensureNoteBlockLocked() {
        if (noteBlockHandle != 0L) return
        val handle = NoteBlockSynth.create(sampleRate)
        if (handle == 0L) {
            throw IllegalStateException("音符盒合成器初始化失败")
        }
        noteBlockHandle = handle
        invalidateNoteBlockSent()
        updateRenderSnapshot()
    }

    /** 随包音色库从 assets 提取到 filesDir（mmap 需要真实文件）。 */
    private val extractLock = Any()

    private fun extractBuiltinLocked(entry: SoundFontEntry): File =
        synchronized(extractLock) {
            val assetName = entry.assetName
                ?: throw IllegalStateException("随包音色库缺少资源名")
            val expected = try {
                appContext.assets.openFd(assetName).use { it.length }
            } catch (_: Exception) {
                0L // assets 里 sf2 若被压缩 openFd 失败：只要求非空
            }
            val file = File(appContext.filesDir, assetName)
            if (file.isFile && file.length() > 0 &&
                (expected <= 0 || file.length() == expected)
            ) {
                return@synchronized file
            }
            val tmp = File(appContext.filesDir, "$assetName.tmp")
            try {
                appContext.assets.open(assetName).use { input ->
                    tmp.outputStream().use { output -> input.copyTo(output) }
                }
            } catch (e: Exception) {
                tmp.delete()
                throw IllegalStateException(
                    "随包音色库「${entry.shortName}」资源缺失或读取失败",
                )
            }
            if (tmp.length() <= 0 ||
                (expected > 0 && tmp.length() != expected)
            ) {
                tmp.delete()
                throw IllegalStateException(
                    "随包音色库「${entry.shortName}」不完整",
                )
            }
            if (file.exists()) file.delete()
            if (!tmp.renameTo(file)) {
                tmp.copyTo(file, overwrite = true)
                tmp.delete()
            }
            file
        }

    /** 加载音色库返回 native 句柄（mmap 零拷贝）；失败抛错。 */
    private fun loadFontHandle(entry: SoundFontEntry): Long {
        if (entry.isDownloadable && !entry.isDownloaded) {
            throw IllegalStateException(
                "「${entry.shortName}」尚未下载，请先在音色窗下载",
            )
        }
        val file = if (entry.assetName != null) {
            extractBuiltinLocked(entry)
        } else {
            entry.file
                ?: throw IllegalStateException("音色库文件不存在")
        }
        if (entry.assetName == null) {
            val problem = SoundFontValidator.validate(file)
            if (problem != null) throw IllegalStateException(problem)
        }
        val handle = NativeSynth.create(file.absolutePath, sampleRate)
        if (handle == 0L) {
            throw IllegalStateException(
                "合成器无法解析这个音色库（损坏或不兼容）",
            )
        }
        return handle
    }

    // 已预热/排队中的 (曲目实例, 句柄)：seek/暂停重播/切模式
    // 反复 startLocked 时不再全扫 events 也不重复 native 预热。
    private class PrewarmKey(
        val parsed: CoreParsed,
        val handle: Long,
    )

    @Volatile private var lastPrewarmKey: PrewarmKey? = null

    /** 后台预热当前曲用到的 preset 采样页（大库缺页抖动挪出渲染）。 */
    private fun prewarmAsync(parsed: CoreParsed) {
        if (!useSf2()) return
        val handle = fontHandle
        val previous = lastPrewarmKey
        if (previous != null && previous.parsed === parsed &&
            previous.handle == handle
        ) {
            return
        }
        val key = PrewarmKey(parsed, handle)
        lastPrewarmKey = key
        // program/bank 全扫也挪到预热线程：control 线程不被
        // 事件密集曲堵住（seek/切歌指令排队等待）。
        prewarmFuture = prewarmExecutor.submit(Runnable {
            // 已被更新的预热请求取代，或句柄已切换：跳过。
            // destroy 与预热同单线程池串行，不会并发销毁。
            if (lastPrewarmKey !== key || fontHandle != handle) {
                return@Runnable
            }
            val programs = mutableSetOf(0)
            val banks = mutableSetOf(0, 128)
            for (channel in parsed.channels) {
                programs.add(channel.program)
            }
            for (event in parsed.events) {
                when {
                    event.kind == 0xC0 -> programs.add(event.data1)
                    event.kind == 0xB0 && event.data1 == 0 ->
                        banks.add(event.data2)
                }
            }
            // bank×program 笛卡尔积封顶：异常曲目多 bank 时只
            // 预热默认/鼓 bank，避免触页量爆炸拖慢后台。
            val effectiveBanks =
                if (banks.size * programs.size > 1024) {
                    setOf(0, 128)
                } else {
                    banks
                }
            val encoded = mutableSetOf<Int>()
            for (bank in effectiveBanks) {
                for (program in programs) {
                    encoded.add((bank shl 8) or program)
                }
            }
            if (encoded.isEmpty()) return@Runnable
            if (lastPrewarmKey === key && fontHandle == handle) {
                NativeSynth.prewarm(handle, encoded.toIntArray())
            }
        })
    }

    // MARK: - 试听（audition）

    /**
     * 试听一个音（琴键/音轨预览）：用当前发声模式触发。
     * 播放中混进正在渲染的合成器（借空闲通道，不掐原音、
     * 不改借用通道跟踪状态）；未播放时临时渲染约 0.9 秒
     * PCM 播出。移调同样生效（鼓除外，鼓借旋律通道也发
     * 鼓音色且不移调）。16 通道全占用且播放中时不借原
     * 通道硬发（会掐原音/改乐器污染播放状态），仅当乐器
     * 与原通道一致且同音高未在响时才在原通道发声。
     */
    fun audition(
        channel: Int,
        program: Int,
        pitch: Int,
        velocity: Int = 100,
    ) {
        val ch = channel.coerceIn(0, 15)
        val prog = program.coerceIn(0, 127)
        val notePitch = pitch.coerceIn(0, 127)
        val vel = velocity.coerceIn(1, 127)
        controlExecutor.execute {
            try {
                // 试听与工坊预览共用渲染线程/合成器：
                // 试听接管先停预览，不排队等整曲播完
                if (gamePreviewActive) stopGamePreview()
                if (!_state.value.isPlaying) {
                    applyPendingSampleRateLocked()
                }
                ensureNoteBlockLocked()
                if (soundMode == SoundMode.REAL &&
                    (fontHandle == 0L ||
                        loadedFontId != selectedFont?.id)
                ) {
                    // 换句柄前先等旧试听退出，防 destroy 并发。
                    if (!cancelPreviewAndWait()) return@execute
                    ensureFontLocked()
                }
                // 借空闲通道试听：优先未用旋律通道，其次未用
                // 鼓通道（乐器显式指定，借道不改其身份）；
                // 全占用时 spare=-1 走原通道受限路径。
                val spare = (15 downTo 0).firstOrNull {
                    it != 9 && it !in usedChannels
                } ?: if (9 !in usedChannels) 9 else -1
                if (_state.value.isPlaying) {
                    if (spare < 0) {
                        val sameInstrument = ch == 9 ||
                            prog == channelPrograms[ch]
                        val onPitch = if (ch == 9) {
                            notePitch
                        } else {
                            shiftedPitch(ch, notePitch)
                        }
                        val pitchBusy = onPitch >= 0 &&
                            noteHoldCounts[ch * 128 + onPitch] > 0
                        if (!sameInstrument || pitchBusy || onPitch < 0) {
                            return@execute
                        }
                    }
                    val genAtOn = previewGeneration.get()
                    postSynthOp {
                        val handle = auditionNoteOn(
                            spare, ch, prog, notePitch, vel,
                        ) ?: return@postSynthOp
                        previewOffExecutor.schedule(Runnable {
                            // 期间切歌/暂停/重播已 reset 合成器，
                            // 旧释放不许误杀新曲同通道。
                            if (genAtOn == previewGeneration.get()) {
                                postSynthOp { auditionNoteOff(handle) }
                            }
                        }, 600, TimeUnit.MILLISECONDS)
                    }
                    return@execute
                }
                if (!requestAudioFocus()) {
                    reportError("音频焦点被占用（如通话中），试听已取消")
                    return@execute
                }
                val previewGen = previewGeneration.incrementAndGet()
                previewFuture = previewExecutor.submit(Runnable {
                    if (previewGen != previewGeneration.get()) {
                        drainSynthOps()
                        return@Runnable
                    }
                    runAuditionPreview(
                        previewGen, spare, ch, prog, notePitch, vel,
                    )
                })
            } catch (e: Exception) {
                reportError("试听失败：${e.message ?: "未知错误"}")
            }
        }
    }

    /** [audition] 别名，与旧引擎命名对齐。 */
    fun previewNote(channel: Int, program: Int, pitch: Int) =
        audition(channel, program, pitch)

    /** 工坊实时预览音：tick=游戏 tick，midi=导出
     *  实际音高（pitch 直算等效），program=游戏音色
     *  映射的 GM 真实采样乐器，isDrums 走鼓组通道。
     *  居中、不叠主播放移调/弯音/静音（静音移调已
     *  在 effectiveNotes 里决定这批音本身）。 */
    data class GamePreviewNote(
        val tick: Int,
        val program: Int,
        val midi: Int,
        val velocity: Int,
        val isDrums: Boolean,
        var releaseTick: Int = 0,
    ) {
        /** 每种乐器固定通道：同通道中途换 program
         *  会让在响长音串音色（旧版全挤一个借用通道
         *  逐音换 preset，长音/释放全串）。 */
        val channel: Int
            get() = when {
                isDrums -> 9
                program == 32 -> 1   // bass
                program == 24 -> 2   // guitar
                program == 73 -> 3   // flute
                program == 9 -> 4    // bell
                else -> 0            // harp 及其余
            }
    }

    private val _gamePreviewPlaying =
        kotlinx.coroutines.flow.MutableStateFlow(false)
    val gamePreviewPlaying:
        kotlinx.coroutines.flow.StateFlow<Boolean> =
        _gamePreviewPlaying
    private val _gamePreviewPaused =
        kotlinx.coroutines.flow.MutableStateFlow(false)
    val gamePreviewPaused:
        kotlinx.coroutines.flow.StateFlow<Boolean> =
        _gamePreviewPaused
    private val _gamePreviewPreparing =
        kotlinx.coroutines.flow.MutableStateFlow(false)
    val gamePreviewPreparing:
        kotlinx.coroutines.flow.StateFlow<Boolean> =
        _gamePreviewPreparing
    private val _gamePreviewProgress =
        kotlinx.coroutines.flow.MutableStateFlow(0f)
    val gamePreviewProgress:
        kotlinx.coroutines.flow.StateFlow<Float> =
        _gamePreviewProgress
    private val _gamePreviewDuration =
        kotlinx.coroutines.flow.MutableStateFlow(0.0)
    val gamePreviewDuration:
        kotlinx.coroutines.flow.StateFlow<Double> =
        _gamePreviewDuration
    /** 实际发声口径明示：真实音色包名，或合成回退。 */
    private val _gamePreviewTimbreLabel =
        kotlinx.coroutines.flow.MutableStateFlow("真实音色包")
    val gamePreviewTimbreLabel:
        kotlinx.coroutines.flow.StateFlow<String> =
        _gamePreviewTimbreLabel

    // 预览会话（暂停/拖动保留，改参/切页/主播放清）
    @Volatile private var gamePreviewNotes:
        List<GamePreviewNote> = emptyList()
    @Volatile private var gamePreviewPositionSec = 0.0
    @Volatile private var gamePreviewAutoplayIntent = false
    @Volatile private var gamePreviewFontHandle = 0L
    @Volatile private var gamePreviewUsingSf2 = false

    val gamePreviewActive: Boolean
        get() = _gamePreviewPlaying.value ||
            _gamePreviewPaused.value ||
            _gamePreviewPreparing.value

    /** 归一化：首音 tick 归零（注入含 5 tick 起始
     *  偏移/存档绝对 tick，不留死寂前奏）、排序、
     *  钳制、算释放时刻。游戏音一次采样衰减无
     *  noteOff；SF2 持续音色（长笛）必须释放：
     *  旋律 1.0s、长笛 0.45s、鼓 0.3s，且不晚于
     *  同通道同音高下一音前 1 tick。 */
    private fun normalizedGamePreview(
        notes: List<GamePreviewNote>,
    ): List<GamePreviewNote> {
        val first = notes.minOfOrNull { it.tick }
            ?: return emptyList()
        val sorted = notes.map {
            it.copy(
                tick = maxOf(0, it.tick - first),
                program = it.program.coerceIn(0, 127),
                midi = it.midi.coerceIn(0, 127),
                velocity = it.velocity.coerceIn(1, 127),
            )
        }.sortedWith(
            compareBy({ it.tick }, { it.channel }),
        )
        val nextTickByKey = HashMap<Int, Int>()
        for (index in sorted.indices.reversed()) {
            val note = sorted[index]
            val hold = when {
                note.isDrums -> 6
                note.program == 73 -> 9
                else -> 20
            }
            var release = note.tick + hold
            val key = note.channel * 128 + note.midi
            nextTickByKey[key]?.let { next ->
                release = minOf(
                    release, maxOf(note.tick + 1, next - 1),
                )
            }
            note.releaseTick = release
            nextTickByKey[key] = note.tick
        }
        return sorted
    }

    /** 全停清会话（改参/切来源/切页/主播放接管）。 */
    fun stopGamePreview() {
        previewGeneration.incrementAndGet()
        clearGamePreviewSession()
    }

    private fun clearGamePreviewSession() {
        gamePreviewNotes = emptyList()
        gamePreviewPositionSec = 0.0
        gamePreviewAutoplayIntent = false
        gamePreviewFontHandle = 0L
        gamePreviewUsingSf2 = false
        _gamePreviewPlaying.value = false
        _gamePreviewPaused.value = false
        _gamePreviewPreparing.value = false
        _gamePreviewProgress.value = 0f
        _gamePreviewDuration.value = 0.0
        _gamePreviewTimbreLabel.value = "真实音色包"
    }

    /** 暂停保留会话与进度（旧版只有停止归零）。 */
    fun pauseGamePreview() {
        if (_gamePreviewPreparing.value) {
            gamePreviewAutoplayIntent = false
            _gamePreviewPaused.value =
                gamePreviewNotes.isNotEmpty()
            return
        }
        if (!_gamePreviewPlaying.value) return
        previewGeneration.incrementAndGet()
        _gamePreviewPlaying.value = false
        _gamePreviewPaused.value =
            gamePreviewNotes.isNotEmpty()
        val duration = _gamePreviewDuration.value
        _gamePreviewProgress.value = if (duration > 0) {
            (gamePreviewPositionSec / duration)
                .toFloat().coerceIn(0f, 1f)
        } else {
            0f
        }
    }

    @Suppress("ReturnCount")
    fun resumeGamePreview(): Boolean {
        if (_gamePreviewPlaying.value) return true
        if (gamePreviewNotes.isEmpty()) return false
        if (_state.value.isPlaying ||
            _state.value.isPreparing
        ) {
            return false
        }
        if (_gamePreviewPreparing.value) {
            gamePreviewAutoplayIntent = true
            return true
        }
        if (gamePreviewPositionSec >=
            _gamePreviewDuration.value - 0.05
        ) {
            gamePreviewPositionSec = 0.0
        }
        _gamePreviewPreparing.value = true
        gamePreviewAutoplayIntent = true
        val gen = previewGeneration.incrementAndGet()
        controlExecutor.execute {
            prepareAndLaunchGamePreview(gen)
        }
        return true
    }

    /** 进度拖动：播放中从落点续播，暂停只落点。 */
    fun seekGamePreview(fraction: Float) {
        if (gamePreviewNotes.isEmpty() ||
            !fraction.isFinite()
        ) {
            return
        }
        val duration = _gamePreviewDuration.value
        if (duration <= 0) return
        val target = fraction.coerceIn(0f, 1f) * duration
        gamePreviewPositionSec = target
        _gamePreviewProgress.value =
            fraction.coerceIn(0f, 1f)
        if (_gamePreviewPlaying.value) {
            if (_state.value.isPlaying) {
                stopGamePreview()
                return
            }
            val gen = previewGeneration.incrementAndGet()
            previewFuture = previewExecutor.submit(Runnable {
                runGamePreview(gen, target)
            })
        }
    }

    /**
     * 起播新预览：主播放/准备中拒绝（返回 false 由
     * UI 提示先暂停）；播放中再点=暂停，暂停中再
     * 点=续播。发声恒真实音色包（不跟随主播放
     * 模式）：已有句柄用已有，无句柄加载内置
     * TimGM6mb（不走 ensureFontLocked 改全局模式/
     * 选中库/持久化），加载失败合成回退并明示。
     */
    fun toggleGamePreview(
        notes: List<GamePreviewNote>,
    ): Boolean {
        if (_gamePreviewPlaying.value) {
            pauseGamePreview()
            return true
        }
        if (_gamePreviewPaused.value ||
            _gamePreviewPreparing.value
        ) {
            return resumeGamePreview()
        }
        if (notes.isEmpty() || _state.value.isPlaying ||
            _state.value.isPreparing
        ) {
            return false
        }
        val normalized = normalizedGamePreview(notes)
        if (normalized.isEmpty()) return false
        gamePreviewNotes = normalized
        _gamePreviewDuration.value =
            (normalized.last().tick / 20.0) + 1.2
        gamePreviewPositionSec = 0.0
        _gamePreviewProgress.value = 0f
        _gamePreviewPaused.value = true
        _gamePreviewPreparing.value = true
        gamePreviewAutoplayIntent = true
        val gen = previewGeneration.incrementAndGet()
        controlExecutor.execute {
            prepareAndLaunchGamePreview(gen)
        }
        return true
    }

    /** control 线程备音色并起渲染（与主播放启停
     *  同线程串行，防抢合成器竞态）。 */
    private fun prepareAndLaunchGamePreview(gen: Int) {
        try {
            if (gen != previewGeneration.get()) return
            // 试听与预览共用 previewExecutor：旧试听
            // 先作废等退出，不排队堵预览（反之亦然，
            // 见 audition 入口 stopGamePreview）。
            // 本函数已在 control 线程，cancel 的等待
            // 只等试听线程不死锁。
            if (previewFuture?.isDone == false &&
                !_gamePreviewPlaying.value
            ) {
                // 上一预览段（暂停/拖动）或试听还在收尾：
                // 等它退出再动句柄，超时放弃本次起播。
                val future = previewFuture
                try {
                    future?.get(2, TimeUnit.SECONDS)
                } catch (_: Exception) {
                    if (gen == previewGeneration.get()) {
                        _gamePreviewPreparing.value = false
                        reportError("预览引擎忙，请稍后再点播放")
                    }
                    return
                }
            }
            if (gen != previewGeneration.get()) return
            applyPendingSampleRateLocked()
            ensureNoteBlockLocked()
            var handle = fontHandle
            var label = if (
                selectedFont != null &&
                loadedFontId == selectedFont?.id
            ) {
                "真实音色 ${selectedFont!!.name}"
            } else {
                "真实音色 TimGM6mb（内置）"
            }
            if (handle == 0L) {
                try {
                    val fallback =
                        soundFontStore.fallbackEntry()
                    handle = loadFontHandle(fallback)
                    installFontHandle(fallback, handle)
                    label = "真实音色 TimGM6mb（内置）"
                } catch (_: Exception) {
                    handle = 0L
                }
            }
            if (gen != previewGeneration.get()) return
            gamePreviewFontHandle = handle
            gamePreviewUsingSf2 = handle != 0L
            _gamePreviewTimbreLabel.value = if (handle != 0L) {
                label
            } else {
                "音色包不可用 · 合成回退"
            }
            _gamePreviewPreparing.value = false
            if (!gamePreviewAutoplayIntent) {
                _gamePreviewPaused.value =
                    gamePreviewNotes.isNotEmpty()
                return
            }
            if (_state.value.isPlaying ||
                _state.value.isPreparing
            ) {
                clearGamePreviewSession()
                reportError("主播放进行中，先暂停再实时预览")
                return
            }
            if (!requestAudioFocus()) {
                clearGamePreviewSession()
                reportError("音频焦点被占用，预览已取消")
                return
            }
            val start = gamePreviewPositionSec
            _gamePreviewPlaying.value = true
            _gamePreviewPaused.value = false
            previewFuture = previewExecutor.submit(Runnable {
                runGamePreview(gen, start)
            })
        } catch (e: Exception) {
            if (gen == previewGeneration.get()) {
                clearGamePreviewSession()
                reportError(
                    "实时预览失败：${e.message ?: "未知错误"}",
                )
            }
        }
    }

    private data class GamePreviewOff(
        val frame: Long,
        val channel: Int,
        val midi: Int,
    )

    /**
     * 预览渲染：帧级时间线分段派发（旧版整块
     * 2048 帧≈42ms 内音符全挤块首，游戏 tick
     * 50ms 的节奏被抹平）；同刻先 off 后 on；
     * CC7 每块按主音量×duck 重申（音量实时跟随，
     * 不吃主播放通道音量/声像/弯音/踏板）。
     * 长曲只保留音符表+在响释放队列，逐块渲染
     * 不整曲预渲染，内存 O(音数)。
     */
    private fun runGamePreview(gen: Int, startSec: Double) {
        val notes = gamePreviewNotes
        val duration = _gamePreviewDuration.value
        var track: AudioTrack? = null
        val usedChannels = notes.map { it.channel }.toSet()
        val sf2Handle = gamePreviewFontHandle
        var useSf2 = gamePreviewUsingSf2 && sf2Handle != 0L
        try {
            if (notes.isEmpty() || _state.value.isPlaying) {
                if (gen == previewGeneration.get()) {
                    clearGamePreviewSession()
                }
                return
            }
            val minBuffer = AudioTrack.getMinBufferSize(
                sampleRate, AudioFormat.CHANNEL_OUT_STEREO,
                AudioFormat.ENCODING_PCM_16BIT,
            )
            if (minBuffer <= 0) {
                throw IllegalStateException("音频输出不可用")
            }
            track = buildAudioTrack(maxOf(minBuffer * 2, 24_576))
            if (track.state != AudioTrack.STATE_INITIALIZED) {
                throw IllegalStateException("音频输出初始化失败")
            }
            setupGamePreviewChannels(
                notes, usedChannels, useSf2, sf2Handle,
            )
            val buffer = ByteBuffer
                .allocateDirect(CHUNK_FRAMES * 4)
                .order(ByteOrder.nativeOrder())
            val framesPerTick = sampleRate / 20.0
            fun frameOf(tick: Int): Long =
                (tick * framesPerTick).toLong()
            val totalFrames =
                (duration * sampleRate).toLong()
            var frame = (startSec * sampleRate).toLong()
                .coerceIn(0L, totalFrames)
            var index = notes.indexOfFirst {
                frameOf(it.tick) >= frame
            }
            if (index < 0) index = notes.size
            val offs = java.util.PriorityQueue<GamePreviewOff>(
                compareBy { it.frame },
            )
            track.play()
            var lastProgressWriteMs = 0L
            while (frame < totalFrames &&
                gen == previewGeneration.get()
            ) {
                // 派发本帧到期事件：off 先于 on
                while (true) {
                    val nextOff = offs.peek()
                    val nextOn = notes.getOrNull(index)
                    val offDue = nextOff != null &&
                        nextOff.frame <= frame
                    val onDue = nextOn != null &&
                        frameOf(nextOn.tick) <= frame
                    if (!offDue && !onDue) break
                    if (offDue) {
                        val off = offs.poll()!!
                        gamePreviewNoteOff(
                            useSf2, sf2Handle,
                            off.channel, off.midi,
                        )
                    }
                    if (onDue && nextOn != null) {
                        index++
                        gamePreviewNoteOn(
                            useSf2, sf2Handle, nextOn,
                        )
                        offs.add(
                            GamePreviewOff(
                                frameOf(nextOn.releaseTick),
                                nextOn.channel, nextOn.midi,
                            ),
                        )
                    }
                }
                val nextEvent = minOf(
                    notes.getOrNull(index)
                        ?.let { frameOf(it.tick) }
                        ?: totalFrames,
                    offs.peek()?.frame ?: totalFrames,
                    totalFrames,
                )
                val segment = minOf(
                    CHUNK_FRAMES.toLong(),
                    maxOf(1L, nextEvent - frame),
                ).toInt()
                // 控制操作（音量刷新等）逐段排空，
                // 不积压到主播放才执行过期操作
                drainSynthOps()
                // 主音量/duck 实时跟随（SF2 CC7 重申；
                // 合成增益在 noteOn 时取，块间重申
                // 通道增益作用于在响长音）
                refreshGamePreviewVolume(
                    usedChannels, useSf2, sf2Handle,
                )
                buffer.clear()
                try {
                    if (useSf2) {
                        NativeSynth.renderMix(
                            longArrayOf(sf2Handle), 0L,
                            buffer, 0, segment,
                        )
                    } else {
                        NativeSynth.renderMix(
                            emptyFontHandles,
                            noteBlockHandle, buffer, 0,
                            segment,
                        )
                    }
                } catch (e: Exception) {
                    if (!useSf2) throw e
                    // SF2 渲染中途失败：切合成回退续播
                    // 并明示，不整段哑掉。
                    useSf2 = false
                    gamePreviewUsingSf2 = false
                    _gamePreviewTimbreLabel.value =
                        "音色包渲染失败 · 合成回退"
                    setupGamePreviewChannels(
                        notes, usedChannels, false, 0L,
                    )
                    buffer.clear()
                    NativeSynth.renderMix(
                        emptyFontHandles, noteBlockHandle,
                        buffer, 0, segment,
                    )
                }
                buffer.position(0)
                var written = 0
                var zeroWrites = 0
                while (written < segment * 4) {
                    if (gen != previewGeneration.get()) break
                    val result = track.write(
                        buffer, segment * 4 - written,
                        AudioTrack.WRITE_BLOCKING,
                    )
                    if (result < 0) break
                    if (result == 0 && ++zeroWrites > 50) break
                    written += result
                }
                frame += segment
                // 进度按可听位置（playbackHead），不按
                // 已写入缓冲位置，暂停续播不跳段。
                val head = track.playbackHeadPosition
                    .toLong() and 0xFFFFFFFFL
                val audible = minOf(
                    frame,
                    (startSec * sampleRate).toLong() + head,
                )
                gamePreviewPositionSec =
                    audible.toDouble() / sampleRate
                // 进度 StateFlow 节流 ≥100ms 才写，防逐段
                // 写入驱动整屏重组；位置本身照常逐段更新，
                // 暂停/拖动取位置不受节流影响。
                val nowMs =
                    android.os.SystemClock.elapsedRealtime()
                if (duration > 0 &&
                    nowMs - lastProgressWriteMs >= 100L
                ) {
                    lastProgressWriteMs = nowMs
                    _gamePreviewProgress.value =
                        (gamePreviewPositionSec / duration)
                            .toFloat().coerceIn(0f, 1f)
                }
            }
            if (gen == previewGeneration.get() &&
                frame >= totalFrames
            ) {
                // 自然播完清会话，进度归零可重播
                clearGamePreviewSession()
            }
        } catch (e: Exception) {
            if (gen == previewGeneration.get()) {
                clearGamePreviewSession()
                reportError(
                    "实时预览失败：${e.message ?: "未知错误"}",
                )
            }
        } finally {
            // 只停预览用过的通道并恢复主播放跟踪状态；
            // 本段在 previewExecutor 串行，下一段
            // （续播/拖动）必在本清理之后才 setup。
            try {
                for (channel in usedChannels) {
                    if (useSf2) {
                        NativeSynth.soundsOff(sf2Handle, channel)
                    } else if (noteBlockHandle != 0L) {
                        NoteBlockSynth.soundsOff(
                            noteBlockHandle, channel,
                        )
                    }
                }
                restoreGamePreviewChannels(
                    usedChannels, useSf2, sf2Handle,
                )
            } catch (_: Exception) {
            }
            try {
                track?.pause()
                track?.flush()
                track?.release()
            } catch (_: Exception) {
            }
        }
    }

    private fun gamePreviewGain(): Float =
        (masterVolume * duckFactor).coerceIn(0f, 1f)

    private fun setupGamePreviewChannels(
        notes: List<GamePreviewNote>,
        usedChannels: Set<Int>,
        useSf2: Boolean,
        sf2Handle: Long,
    ) {
        val programs = HashMap<Int, Pair<Int, Boolean>>()
        for (note in notes) {
            programs[note.channel] =
                note.program to note.isDrums
        }
        for (channel in usedChannels) {
            val (program, drums) = programs[channel]
                ?: (0 to (channel == 9))
            if (useSf2) {
                NativeSynth.setPreset(
                    sf2Handle, channel, program, drums,
                )
                NativeSynth.control(
                    sf2Handle, channel, 11, 127,
                )
                NativeSynth.control(
                    sf2Handle, channel, 10, 64,
                )
                NativeSynth.control(
                    sf2Handle, channel, 64, 0,
                )
                NativeSynth.pitchWheel(
                    sf2Handle, channel, 8192,
                )
            } else if (noteBlockHandle != 0L) {
                NoteBlockSynth.setPedal(
                    noteBlockHandle, channel, false,
                )
                NoteBlockSynth.setChannelPan(
                    noteBlockHandle, channel, 0f,
                )
                NoteBlockSynth.setChannelBend(
                    noteBlockHandle, channel, 0f,
                )
            }
        }
        refreshGamePreviewVolume(
            usedChannels, useSf2, sf2Handle,
        )
    }

    private fun refreshGamePreviewVolume(
        usedChannels: Set<Int>,
        useSf2: Boolean,
        sf2Handle: Long,
    ) {
        val gain = gamePreviewGain()
        for (channel in usedChannels) {
            if (useSf2) {
                NativeSynth.control(
                    sf2Handle, channel, 7,
                    (127 * gain).roundToInt()
                        .coerceIn(0, 127),
                )
            } else if (noteBlockHandle != 0L) {
                NoteBlockSynth.setChannelGain(
                    noteBlockHandle, channel, gain,
                )
                sentNoteBlockGain[channel] = gain
            }
        }
    }

    private fun restoreGamePreviewChannels(
        usedChannels: Set<Int>,
        useSf2: Boolean,
        sf2Handle: Long,
    ) {
        for (channel in usedChannels) {
            if (useSf2) {
                NativeSynth.setPreset(
                    sf2Handle, channel,
                    channelPrograms[channel], channel == 9,
                )
                NativeSynth.control(
                    sf2Handle, channel, 7,
                    scaledVolumeValue(
                        channel,
                        (channelVolumes[channel] * 127f)
                            .roundToInt(),
                    ),
                )
                NativeSynth.control(
                    sf2Handle, channel, 11,
                    (channelExpressions[channel] * 127f)
                        .roundToInt().coerceIn(0, 127),
                )
                NativeSynth.control(
                    sf2Handle, channel, 10,
                    panCcValue(channel),
                )
                NativeSynth.control(
                    sf2Handle, channel, 64,
                    if (channelPedals[channel]) 127 else 0,
                )
                NativeSynth.pitchWheel(
                    sf2Handle, channel,
                    (8192 + channelBends[channel] /
                        channelBendRanges[channel]
                            .coerceAtLeast(0.01f) *
                        8192f).roundToInt()
                        .coerceIn(0, 16383),
                )
            } else if (noteBlockHandle != 0L) {
                NoteBlockSynth.setPedal(
                    noteBlockHandle, channel,
                    channelPedals[channel],
                )
                sendNoteBlockGain(channel)
                sendNoteBlockPan(channel)
                sendNoteBlockBend(
                    channel, channelBends[channel],
                )
            }
        }
    }

    private fun gamePreviewNoteOn(
        useSf2: Boolean,
        sf2Handle: Long,
        note: GamePreviewNote,
    ) {
        if (useSf2) {
            NativeSynth.noteOn(
                sf2Handle, note.channel, note.midi,
                note.velocity,
            )
        } else if (noteBlockHandle != 0L) {
            val instrument = if (note.isDrums) {
                NoteBlockMapping.drumInstrumentForPitch(
                    note.midi,
                )
            } else {
                NoteBlockMapping.instrumentForProgram(
                    note.program,
                )
            }
            NoteBlockSynth.noteOn(
                noteBlockHandle, note.channel, instrument,
                note.midi, note.velocity,
                gamePreviewGain(), 0f, 0f,
            )
        }
    }

    private fun gamePreviewNoteOff(
        useSf2: Boolean,
        sf2Handle: Long,
        channel: Int,
        midi: Int,
    ) {
        if (useSf2) {
            NativeSynth.noteOff(sf2Handle, channel, midi)
        } else if (noteBlockHandle != 0L) {
            NoteBlockSynth.noteOff(
                noteBlockHandle, channel, midi,
            )
        }
    }

    // 试听句柄：seq 区分连点试听，只有最新一次的释放负责
    // 恢复借用通道 preset/CC；旧释放只关自己的音高，不把
    // 后一次试听改过的状态当原状态恢复（旧版单槽 saved
    // 连点即串状态）。borrowed=false 为原通道受限路径，
    // 释放时若原曲同音高已起音则不关（防掐原音）。
    private data class AuditionHandle(
        val seq: Int,
        val spare: Int,
        val channel: Int,
        val onPitch: Int,
        val borrowed: Boolean,
    )

    private val auditionSeq =
        java.util.concurrent.atomic.AtomicInteger(0)
    @Volatile private var auditionActive: AuditionHandle? = null

    /**
     * 在 spare 通道触发试听音（spare=-1 为原通道受限路径），
     * 返回句柄（音高越界 null）。不写任何通道跟踪数组：
     * 音符盒乐器/增益/声像/弯音显式传入，SF2 只改借用
     * 通道 preset/CC 且释放时按跟踪值恢复。鼓试听显式
     * 鼓乐器/鼓 preset 且不移调（旧版借旋律通道发旋律
     * 音色、还被移调，鼓试听全错）。
     */
    private fun auditionNoteOn(
        spare: Int, channel: Int, program: Int, pitch: Int,
        velocity: Int, raw: Boolean = false,
    ): AuditionHandle? {
        val isDrums = channel == 9
        val borrowed = spare >= 0
        val target = if (borrowed) spare else channel
        // raw=工坊实时预览：音高已是导出实际值，
        // 不再叠播放器移调，声像居中、弯音清零。
        val onPitch = if (isDrums || raw) {
            pitch
        } else {
            shiftedPitch(target, pitch)
        }
        if (onPitch < 0) return null
        val handle = AuditionHandle(
            auditionSeq.incrementAndGet(), target, channel,
            onPitch, borrowed,
        )
        auditionActive = handle
        if (useSf2()) {
            if (borrowed) {
                NativeSynth.setPreset(
                    fontHandle, target, program, isDrums,
                )
                NativeSynth.control(
                    fontHandle, target, 7,
                    scaledVolumeValue(channel, 100),
                )
                NativeSynth.control(fontHandle, target, 11, 127)
                NativeSynth.control(
                    fontHandle, target, 10,
                    if (raw) 64 else panCcValue(channel),
                )
                // 借用通道踏板/弯音残留会扣住试听音/偏音高，
                // 先清零，释放时按跟踪值恢复。
                NativeSynth.control(fontHandle, target, 64, 0)
                NativeSynth.pitchWheel(
                    fontHandle, target,
                    if (isDrums) {
                        8192
                    } else {
                        (8192 + channelBends[channel] /
                            channelBendRanges[channel].coerceAtLeast(0.01f) *
                            8192f).roundToInt().coerceIn(0, 16383)
                    },
                )
            }
            NativeSynth.noteOn(fontHandle, target, onPitch, velocity)
        } else {
            if (borrowed) {
                // 踏板残留扣住试听音：先抬起，释放时恢复。
                NoteBlockSynth.setPedal(noteBlockHandle, target, false)
            }
            // 传已算好的 onPitch 且不再移调：借鼓通道发
            // 旋律试听时 shiftedPitch(9) 不移调会偏音高。
            noteBlockNoteOn(
                target, onPitch, velocity,
                instrumentOverride = if (isDrums) {
                    NoteBlockMapping.drumInstrumentForPitch(pitch)
                } else {
                    NoteBlockMapping.instrumentForProgram(program)
                },
                applyTranspose = false,
                gainOverride = effectiveNoteBlockGain(channel),
                panOverride = if (raw) 0f else effectivePan(channel),
                bendOverride = if (isDrums || raw) {
                    0f
                } else {
                    channelBends[channel]
                },
                syncChannelState = false,
            )
        }
        return handle
    }

    /** 释放试听音；最新一次负责恢复借用通道 preset/CC。 */
    private fun auditionNoteOff(handle: AuditionHandle) {
        val isLatest = auditionActive?.seq == handle.seq
        if (isLatest) auditionActive = null
        val target = handle.spare
        // 原通道路径：原曲同音高已起音时不关，防掐原音
        // （试听声部与原音同声部合并，原音 noteOff 会一并
        // 释放；音符盒触发式衰减也不会粘住）。
        val pitchTakenOver = !handle.borrowed &&
            noteHoldCounts[target * 128 + handle.onPitch] > 0
        if (useSf2()) {
            if (!pitchTakenOver) {
                NativeSynth.noteOff(fontHandle, target, handle.onPitch)
            }
            if (handle.borrowed && isLatest) {
                NativeSynth.setPreset(
                    fontHandle, target, channelPrograms[target],
                    target == 9,
                )
                NativeSynth.control(
                    fontHandle, target, 7,
                    scaledVolumeValue(
                        target,
                        (channelVolumes[target] * 127f).roundToInt(),
                    ),
                )
                NativeSynth.control(
                    fontHandle, target, 11,
                    (channelExpressions[target] * 127f).roundToInt()
                        .coerceIn(0, 127),
                )
                NativeSynth.control(
                    fontHandle, target, 10, panCcValue(target),
                )
                NativeSynth.control(
                    fontHandle, target, 64,
                    if (channelPedals[target]) 127 else 0,
                )
                NativeSynth.pitchWheel(
                    fontHandle, target,
                    (8192 + channelBends[target] /
                        channelBendRanges[target].coerceAtLeast(0.01f) *
                        8192f).roundToInt().coerceIn(0, 16383),
                )
            }
        } else if (noteBlockHandle != 0L) {
            if (!pitchTakenOver) {
                NoteBlockSynth.noteOff(
                    noteBlockHandle, target, handle.onPitch,
                )
            }
            if (handle.borrowed && isLatest) {
                // 恢复借用通道 native 状态到跟踪口径：试听
                // noteOn 在 native 内部同步过增益/声像/弯音，
                // 不恢复会让该通道后续长音带试听参数；已
                // 发送缓存一并失效，下个音重新差值同步。
                NoteBlockSynth.setPedal(
                    noteBlockHandle, target, channelPedals[target],
                )
                sendNoteBlockGain(target)
                sendNoteBlockPan(target)
                sendNoteBlockBend(target, channelBends[target])
            }
        }
    }

    /** 非播放试听：在试听线程渲染约 0.9 秒 PCM 直出。 */
    private fun runAuditionPreview(
        previewGen: Int,
        spare: Int,
        channel: Int,
        program: Int,
        pitch: Int,
        velocity: Int,
    ) {
        var track: AudioTrack? = null
        var auditionHandle: AuditionHandle? = null
        try {
            val minBuffer = AudioTrack.getMinBufferSize(
                sampleRate, AudioFormat.CHANNEL_OUT_STEREO,
                AudioFormat.ENCODING_PCM_16BIT,
            )
            if (minBuffer <= 0) {
                throw IllegalStateException("音频输出不可用")
            }
            track = buildAudioTrack(maxOf(minBuffer * 2, 24_576))
            if (track.state != AudioTrack.STATE_INITIALIZED) {
                throw IllegalStateException("音频输出初始化失败")
            }
            val buffer = ByteBuffer.allocateDirect(CHUNK_FRAMES * 4)
                .order(ByteOrder.nativeOrder())
            auditionHandle = auditionNoteOn(
                spare, channel, program, pitch, velocity,
            )
            track.play()
            val totalChunks = 20
            for (chunk in 0 until totalChunks) {
                if (previewGen != previewGeneration.get()) break
                drainSynthOps()
                if (chunk == 12) {
                    // 两模式都要 noteOff：音符盒长音不释放会一直
                    // 保持 sustain，SF2 长音同理。
                    auditionHandle?.let { auditionNoteOff(it) }
                    auditionHandle = null
                }
                renderChunk(buffer, 0, CHUNK_FRAMES)
                buffer.clear()
                var written = 0
                var zeroWrites = 0
                while (written < CHUNK_FRAMES * 4) {
                    if (previewGen != previewGeneration.get()) break
                    val result = track.write(
                        buffer, CHUNK_FRAMES * 4 - written,
                        AudioTrack.WRITE_BLOCKING,
                    )
                    if (result < 0) break
                    if (result == 0 && ++zeroWrites > 50) break
                    written += result
                }
            }
            if (previewGen == previewGeneration.get()) {
                // 尾音排空再停，避免截断混响尾巴。
                Thread.sleep(120)
            }
        } catch (_: Exception) {
            // 试听失败不打扰主流程（开播/切歌作废也走这里收尾）
        } finally {
            // 若在 noteOff 前被作废，补释放并恢复借用通道；
            // 句柄已置 null 说明正常释放过。
            auditionHandle?.let { handle ->
                try {
                    auditionNoteOff(handle)
                } catch (_: Exception) {
                }
            }
            drainSynthOps()
            try {
                track?.pause()
                track?.flush()
                track?.stop()
            } catch (_: Exception) {
            }
            track?.release()
        }
    }

    private fun buildAudioTrack(bufferBytes: Int): AudioTrack =
        AudioTrack.Builder()
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                    .build(),
            )
            .setAudioFormat(
                AudioFormat.Builder()
                    .setSampleRate(sampleRate)
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_STEREO)
                    .build(),
            )
            .setBufferSizeInBytes(bufferBytes)
            .setTransferMode(AudioTrack.MODE_STREAM)
            .build()

    // MARK: - 内部启停（control 线程）

    private fun startLocked(fromPosition: Double) {
        // 先作废并等试听清理完再启渲染，防并发进 native 与
        // 试听 finally 误杀新曲声部。
        if (!cancelPreviewAndWait()) {
            setAnchor(lastPosition, playing = false)
            _state.update {
                it.copy(isPreparing = false, isPlaying = false)
            }
            reportError("试听未结束，播放引擎忙，请稍后再点播放")
            return
        }
        val parsed = _state.value.parsed ?: return
        // 上一渲染线程停超时还没退出（僵尸）：绝不启新线程与它
        // 并发进 native，等它真正退出后用户再点播放。
        val previous = renderThread
        if (previous != null && previous.isAlive) {
            setAnchor(lastPosition, playing = false)
            _state.update {
                it.copy(isPreparing = false, isPlaying = false)
            }
            reportError("播放引擎未响应（上一播放线程未退出），请稍后再点播放")
            return
        }
        renderThread = null
        _state.update { it.copy(isPreparing = true) }
        try {
            // 路由变化挂起的采样率在开播前应用（渲染已停，
            // 重建句柄不打断发声）。
            applyPendingSampleRateLocked()
            ensureNoteBlockLocked()
            if (soundMode == SoundMode.REAL) {
                // 加载失败内部回退（TimGM6mb→音符盒）并报错，
                // 仍继续播放，不哑。
                ensureFontLocked()
            }
            prewarmAsync(parsed)
        } catch (e: Exception) {
            _state.update {
                it.copy(isPreparing = false, isPlaying = false)
            }
            reportError("音色加载失败：${e.message ?: "未知错误"}")
            return
        }
        if (!requestAudioFocus()) {
            _state.update {
                it.copy(isPreparing = false, isPlaying = false)
            }
            reportError("音频焦点被占用（如通话中），请稍后再点播放")
            return
        }
        synthOps.clear()
        generation += 1
        val gen = generation
        val from = fromPosition.coerceIn(
            0.0, maxOf(0.0, _state.value.duration),
        )
        // 锚点先冻结：渲染建轨+chase 期间播放头不假走，
        // 首块写出后渲染线程把锚点翻为 playing
        setAnchor(from, playing = false)
        dispatchPosition = from
        _state.update { it.copy(isPreparing = false, isPlaying = true) }
        startForegroundService()
        val thread = Thread(
            { renderLoop(gen, parsed, from) },
            "core2-render",
        ).apply { isDaemon = true }
        renderThread = thread
        thread.start()
        CorePlaybackService.refresh(appContext)
    }

    private fun pauseLocked() {
        // 已暂停但引擎还在转（准备中/尾巴/僵尸渲染）时
        // 也要停引擎，不只翻状态标记。
        if (!_state.value.isPlaying &&
            !_state.value.isPreparing &&
            renderThread?.isAlive != true
        ) {
            return
        }
        val settled = positionNow()
        val current = _state.value
        // join 最长数秒：先冻结，UI 不冲过头再 snap 回
        setAnchor(settled, playing = false)
        stopRenderOrReport()
        setAnchor(settled, playing = false)
        persistResume(current.currentTrack, settled, current.duration)
        _state.update {
            it.copy(isPlaying = false, isPreparing = false)
        }
        CorePlaybackService.refresh(appContext)
    }

    /**
     * 停渲染并处理超时：超时统一落 isPlaying=false 并报错，
     * 返回 false 让调用方放弃本次切换；pause/stop 可忽略返回值。
     */
    private fun stopRenderOrReport(): Boolean {
        if (stopRenderThreadLocked()) return true
        setAnchor(lastPosition, playing = false)
        _state.update { it.copy(isPlaying = false, isPreparing = false) }
        reportError("播放引擎未响应（上一播放线程未退出），请稍后再试")
        if (::appContext.isInitialized) {
            CorePlaybackService.refresh(appContext)
        }
        return false
    }

    /**
     * 停渲染线程并等它退出。返回 true = 已确认退出（可安全
     * destroy 句柄/启新线程）；超时返回 false 并保留 renderThread
     * 作僵尸标记，杜绝 use-after-free 并发进 native。
     */
    private fun stopRenderThreadLocked(): Boolean {
        generation += 1
        // 主暂停/停渲染时预览同暂停保留进度，
        // 不只作废代际留假播放态
        pauseGamePreview()
        synthOps.clear()
        val thread = renderThread
        // 先停并清空已排队音频：解阻塞 write + 杜绝旧尾巴叠加。
        currentTrack?.let { track ->
            try {
                track.pause()
                track.flush()
            } catch (_: Exception) {
            }
        }
        if (thread != null && thread.isAlive &&
            thread !== Thread.currentThread()
        ) {
            thread.join(2000)
            if (thread.isAlive) thread.join(3000)
        }
        if (thread != null && thread.isAlive) return false
        renderThread = null
        if (fontHandle != 0L) NativeSynth.reset(fontHandle)
        if (noteBlockHandle != 0L) {
            NoteBlockSynth.reset(noteBlockHandle)
            invalidateNoteBlockSent()
        }
        clearHoldCounts()
        return true
    }

    /** 自然播完回调（control 线程）：按循环模式决定下一步。 */
    private fun handleFinishedLocked(gen: Int) {
        // 代际已变说明用户已切歌/暂停/seek，旧回调丢弃。
        if (gen != generation) return
        if (_state.value.currentTrack == null) return
        // 自然播完清断点，自动连播下一首从头（不读其旧断点）。
        persistResume(
            _state.value.currentTrack,
            _state.value.duration,
            _state.value.duration,
        )
        setAnchor(_state.value.duration, playing = false)
        _state.update { it.copy(isPlaying = false) }
        CorePlaybackService.refresh(appContext)
        synthOps.clear()
        val hasQueue = queueSnapshot().isNotEmpty()
        when {
            // 单曲循环正常在渲染线程内无缝重播；走到这里说明
            // 尾巴期间才切到单曲，仍重播本曲而非误跳下一首。
            // 列表模式下当前曲已被移出队列时，playAdjacent
            // 优先跳移出时记下的原下一首。
            repeatMode == RepeatMode.ONE -> startLocked(0.0)
            // 自然播完才无条件 autoplay 自动续播；
            // 手动上下首走 next/previous 的真实意图。
            repeatMode == RepeatMode.SHUFFLE && hasQueue ->
                playRandom(autoplay = true, resume = false)
            hasQueue -> playAdjacent(
                offset = 1, autoplay = true, resume = false,
            )
            else -> {
                resumeOnFocusGain.set(false)
                abandonAudioFocus()
            }
        }
    }

    // MARK: - 渲染线程

    /**
     * 渲染循环：按块推进曲目位置，块内事件按帧偏移分段派发
     * （事件调度提前量 = 当前块 + AudioTrack 缓冲，派发发生在
     * 可听时刻之前，锚点按已排队帧数补偿回可听位置）。
     * 变速只改位置推进速度，不改采样率，音高不变。
     */
    private fun renderLoop(
        gen: Int,
        parsed: CoreParsed,
        startPosition: Double,
    ) {
        try {
            Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO)
        } catch (_: Exception) {
        }
        val minBuffer = AudioTrack.getMinBufferSize(
            sampleRate, AudioFormat.CHANNEL_OUT_STEREO,
            AudioFormat.ENCODING_PCM_16BIT,
        )
        if (minBuffer <= 0) {
            controlExecutor.execute {
                if (gen != generation) return@execute
                setAnchor(lastPosition, playing = false)
                _state.update { it.copy(isPlaying = false) }
                reportError("音频输出不可用，请检查系统音量/输出设备后重试")
            }
            return
        }
        // 约 186ms 缓冲抗欠载；锚点已按排队帧数补偿，延迟不影响同步。
        val track = buildAudioTrack(maxOf(minBuffer * 3, 32_768))
        if (track.state != AudioTrack.STATE_INITIALIZED) {
            track.release()
            controlExecutor.execute {
                if (gen != generation) return@execute
                setAnchor(lastPosition, playing = false)
                _state.update { it.copy(isPlaying = false) }
                reportError("音频输出初始化失败，请检查系统音量/输出设备后重试")
            }
            return
        }
        currentTrack = track
        try {
            var position = startPosition
            // seek chase：恢复乐器/CC/弯音/踏板 + 长音补触发，
            // 返回第一个 time >= position 的事件下标。
            var eventIndex = applyStateAt(parsed, position)
            // 渲染热路径局部化：免每块/每事件重复字段与 volatile 读。
            val events = parsed.events
            val eventCount = events.size
            val parsedDuration = parsed.duration
            val sr = sampleRate
            val chunkSeconds = CHUNK_FRAMES.toDouble() / sr
            val buffer = ByteBuffer.allocateDirect(CHUNK_FRAMES * 4)
                .order(ByteOrder.nativeOrder())
            var lastReported = -1.0
            var framesWrittenTotal = 0L
            // Kestrel 黑 MIDI 同 tick 窗口聚合（渲染线程局部，
            // 随代际生灭）：同 tick 内同 (channel,pitch,
            // velocity) 重复 noteOn 不论相邻与否都合并计数，
            // flush 时合一声部、增益按重复数相加（封顶 8
            // 倍）。旧版只合相邻重复，多轨黑 MIDI 重复音被
            // 其他轨道音符隔开，命中率近零。控制事件只
            // flush 本通道待发音（乐器/CC/弯音顺序不被打
            // 乱），noteOff 只 flush 同通道同音高待发音
            // （同 tick on-off-on 重触发语义保留），其余
            // 通道聚合不受影响。每块结束必 flush，块边界
            // 缓冲恒空；暂停/seek/切歌停线程丢弃不串段。
            // noteOff 计数配对在 dispatch 内（合并 N 音的
            // N 个 noteOff 归零才释放，踏板计数同理）。
            class MergeEntry(var event: CoreEvent, var count: Int)
            val mergePending = LinkedHashMap<Int, MergeEntry>()
            val mergePool = ArrayDeque<MergeEntry>()
            // 单块 noteOn 预算（合并组占 1）：iOS 512/25ms
            // tick，按安卓块歌曲时长等比换算（48k 一块
            // 42.7ms ≈ 874），速率口径一致约 2 万音/秒。
            var noteOnBudget = 0
            fun flushEntry(entry: MergeEntry) {
                if (noteOnBudget > 0) {
                    noteOnBudget -= 1
                    dispatch(entry.event, entry.count)
                }
                // 预算超额整组丢弃：不计数，其 noteOff 到达
                // 时计数为 0 被抑制，不误杀同音高长音。
                if (mergePool.size < 512) mergePool.addLast(entry)
            }
            fun flushAllMerged() {
                if (mergePending.isEmpty()) return
                val entries = mergePending.values.toList()
                mergePending.clear()
                for (entry in entries) flushEntry(entry)
            }
            fun flushMergedBefore(time: Double) {
                if (mergePending.isEmpty()) return
                val iterator = mergePending.entries.iterator()
                while (iterator.hasNext()) {
                    val entry = iterator.next().value
                    if (entry.event.time < time) {
                        iterator.remove()
                        flushEntry(entry)
                    }
                }
            }
            fun flushMergedChannel(channel: Int) {
                if (mergePending.isEmpty()) return
                val iterator = mergePending.entries.iterator()
                while (iterator.hasNext()) {
                    val entry = iterator.next().value
                    if (entry.event.channel == channel) {
                        iterator.remove()
                        flushEntry(entry)
                    }
                }
            }
            fun flushMergedPitch(channel: Int, pitch: Int) {
                if (mergePending.isEmpty()) return
                val iterator = mergePending.entries.iterator()
                while (iterator.hasNext()) {
                    val entry = iterator.next().value
                    if (entry.event.channel == channel &&
                        entry.event.data1 == pitch
                    ) {
                        iterator.remove()
                        flushEntry(entry)
                    }
                }
            }
            // 可听位置下限（AB/单曲跳回后重置，防锚点被旧缓冲拉回）。
            var audibleFloor = startPosition
            track.play()
            while (gen == generation) {
                drainSynthOps()
                // 睡眠定时按真实时间递减（与变速无关）。
                val sleepLeft = sleepRemaining
                if (sleepLeft != null && sleepLeft.isFinite()) {
                    val next = sleepLeft - chunkSeconds
                    if (next <= 0) {
                        sleepRemaining = null
                        _state.update { it.copy(sleepMinutes = null) }
                        controlExecutor.execute {
                            if (gen == generation) pauseLocked()
                        }
                        break
                    }
                    sleepRemaining = next
                    val mins = ceil(next / 60).toInt()
                    if (_state.value.sleepMinutes != mins) {
                        _state.update { it.copy(sleepMinutes = mins) }
                    }
                }
                val currentRate = if (rate.isFinite()) {
                    rate.toDouble().coerceIn(0.5, 1.5)
                } else {
                    1.0
                }
                val chunkStart = position
                var chunkEnd = chunkStart + chunkSeconds * currentRate
                // 块尾裁到 AB 的 B 点/曲终+尾巴，避免整块播过
                // B 点再跳回 A 造成重叠重复。
                val abEndLimit = abEnd
                if (abEndLimit != null && abStart != null &&
                    chunkStart < abEndLimit && chunkEnd > abEndLimit
                ) {
                    chunkEnd = abEndLimit
                }
                val hardEnd = parsedDuration + TAIL_SECONDS
                if (chunkEnd > hardEnd && chunkStart < hardEnd) {
                    chunkEnd = hardEnd
                }
                if (chunkEnd <= chunkStart) break
                val chunkFrames = ((chunkEnd - chunkStart) / currentRate *
                    sr).roundToInt().coerceIn(1, CHUNK_FRAMES)
                var frameCursor = 0
                // 黑 MIDI 防摆烂三闸（与 iOS 同口径）：
                // 1. 过期丢弃：落后派发前沿 >90ms 的 noteOn
                //    直接丢（控制/释放照常保状态），不把过期
                //    音一口气砸进声部池追赶致死亡螺旋；
                // 2. 单块 noteOn 预算：按 iOS 512/25ms 换算
                //    本块歌曲时长，合并组占 1，超额丢后段；
                // 3. 单块扫描上限 20000 事件：病态文件同块
                //    百万事件也只占一块，余量下块按过期消化，
                //    游标/位置永不被密度拖垮。
                noteOnBudget = (512.0 * chunkSeconds * currentRate /
                    0.025).roundToInt().coerceAtLeast(512)
                var scanned = 0
                while (eventIndex < eventCount &&
                    events[eventIndex].time <= chunkEnd
                ) {
                    if (scanned >= 20_000) break
                    scanned += 1
                    val event = events[eventIndex]
                    eventIndex += 1
                    val eventFrame = ((event.time - chunkStart) /
                        currentRate * sr).roundToInt()
                        .coerceIn(frameCursor, chunkFrames)
                    if (eventFrame - frameCursor >= MIN_SEGMENT_FRAMES) {
                        // 段渲染前 flush 更早时刻的合并音（同
                        // 时刻的留到段后在本帧发声，不提前）。
                        flushMergedBefore(event.time)
                        renderChunk(
                            buffer, frameCursor, eventFrame - frameCursor,
                        )
                        frameCursor = eventFrame
                    }
                    val mergeable = event.kind == 0x90 &&
                        event.data2 > 0 &&
                        event.channel in 0..15 &&
                        isAudible(event.channel)
                    when {
                        mergeable &&
                            event.time < chunkStart - 0.09 -> {
                            // 过期 noteOn 丢弃（闸 1）：不计数，
                            // 其 noteOff 后到时被计数表抑制。
                        }
                        mergeable -> {
                            val key = (event.channel * 128 +
                                event.data1.coerceIn(0, 127)) * 128 +
                                event.data2.coerceIn(1, 127)
                            val existing = mergePending[key]
                            if (existing != null &&
                                existing.event.tick == event.tick
                            ) {
                                existing.count += 1
                            } else {
                                if (existing != null) {
                                    // 同键不同 tick：先发旧组
                                    mergePending.remove(key)
                                    flushEntry(existing)
                                }
                                if (mergePending.size >= 2048) {
                                    flushAllMerged()
                                }
                                val entry = mergePool.removeLastOrNull()
                                    ?: MergeEntry(event, 1)
                                entry.event = event
                                entry.count = 1
                                mergePending[key] = entry
                            }
                        }
                        event.kind == 0x80 ||
                            (event.kind == 0x90 && event.data2 == 0) -> {
                            // noteOff 前 flush 同音高待发组，
                            // 保证 on 在 off 前发声且计数配对。
                            if (event.channel in 0..15) {
                                flushMergedPitch(
                                    event.channel, event.data1,
                                )
                            }
                            dispatch(event)
                        }
                        else -> {
                            // 控制/program/弯音只 flush 本通道，
                            // 其他通道同 tick 聚合不被打断。
                            if (event.channel in 0..15) {
                                flushMergedChannel(event.channel)
                            }
                            dispatch(event)
                        }
                    }
                }
                // chunk 结束必 flush，且在尾段渲染之前，
                // 合并音在本块内发声、块边界缓冲恒空。扫描
                // 上限截断时同样 flush 已聚合组，余量事件
                // 下块按过期/预算闸消化。
                flushAllMerged()
                if (frameCursor < chunkFrames) {
                    renderChunk(
                        buffer, frameCursor, chunkFrames - frameCursor,
                    )
                }
                // write 阻塞到缓冲区有空位，天然限速。
                buffer.clear()
                var written = 0
                var zeroWrites = 0
                while (written < chunkFrames * 4 && gen == generation) {
                    val result = track.write(
                        buffer, chunkFrames * 4 - written,
                        AudioTrack.WRITE_BLOCKING,
                    )
                    if (result < 0) {
                        if (gen == generation) {
                            throw IllegalStateException(
                                "音频输出中断（错误码 $result），请重新点播放",
                            )
                        }
                        break
                    }
                    if (result == 0) {
                        if (++zeroWrites > 50) {
                            throw IllegalStateException(
                                "音频输出无响应，请重新点播放",
                            )
                        }
                        Thread.sleep(2)
                    }
                    written += result
                }
                framesWrittenTotal += written / 4
                position = chunkEnd
                dispatchPosition = chunkEnd
                // 锚点对齐可听位置：已写帧数 - 已播帧数 = 缓冲里
                // 还没播的量，旧口径锚点=块尾会让播放头恒超前声音。
                val headFrames = track.playbackHeadPosition.toLong() and
                    0xFFFFFFFFL
                val queuedFrames = (framesWrittenTotal - headFrames)
                    .coerceIn(0L, 65_536L)
                val audible = position -
                    queuedFrames.toDouble() / sr * currentRate
                val audiblePosition = minOf(
                    maxOf(audible, audibleFloor.coerceAtMost(position)),
                    parsedDuration,
                ).let { if (it.isFinite()) maxOf(0.0, it) else position }
                anchor = Anchor(
                    audiblePosition, System.nanoTime(), playing = true,
                    currentRate.toFloat(),
                )
                lastPosition = audiblePosition
                if (position - lastReported >= 0.25) {
                    lastReported = position
                    _positionFlow.value = audiblePosition
                    // 播放中每 5 秒落一次断点：退后台/被杀进程
                    // 也能恢复，不只靠暂停时保存。
                    val nowMs = System.currentTimeMillis()
                    if (nowMs - lastResumeSaveMs >= 5_000L) {
                        lastResumeSaveMs = nowMs
                        val trackId = _state.value.currentTrack?.id
                        val duration = _state.value.duration
                        if (trackId != null) {
                            controlExecutor.execute {
                                if (_state.value.currentTrack?.id ==
                                    trackId && _state.value.isPlaying
                                ) {
                                    library()?.saveResume(
                                        trackId,
                                        positionNow(),
                                        duration,
                                    )
                                }
                            }
                        }
                    }
                }
                val abEndAt = abEnd
                val abStartAt = abStart
                if (abEndAt != null && abStartAt != null &&
                    position >= abEndAt && gen == generation
                ) {
                    // AB 循环到 B 跳回 A 并 chase 恢复状态；
                    // 练习提速每圈 +0.05，上限 1.5（旧引擎口径）。
                    if (practiceSpeedUp && rate < 1.5f) {
                        rate = minOf(
                            1.5f,
                            (rate * 20 + 1).roundToInt() / 20f,
                        )
                        _state.update { it.copy(rate = rate) }
                    }
                    position = abStartAt
                    dispatchPosition = abStartAt
                    audibleFloor = abStartAt
                    // 锚点立即跳回：缓冲排空时外推正好到 A 点，
                    // 播放头不再冲过 B 点等下一块才跳
                    val queuedSec = queuedFrames.toDouble() / sr *
                        currentRate
                    anchor = Anchor(
                        maxOf(0.0, abStartAt - queuedSec),
                        System.nanoTime(), playing = true,
                        currentRate.toFloat(),
                    )
                    lastPosition = maxOf(0.0, abStartAt - queuedSec)
                    eventIndex = applyStateAt(parsed, abStartAt)
                    lastReported = -1.0
                } else if (position >= parsedDuration + TAIL_SECONDS) {
                    if (repeatMode == RepeatMode.ONE &&
                        gen == generation
                    ) {
                        // 单曲循环在渲染线程内无缝重播，不停 AudioTrack。
                        position = 0.0
                        dispatchPosition = 0.0
                        audibleFloor = 0.0
                        val queuedSec = queuedFrames.toDouble() / sr *
                            currentRate
                        anchor = Anchor(
                            maxOf(0.0, -queuedSec),
                            System.nanoTime(), playing = true,
                            currentRate.toFloat(),
                        )
                        lastPosition = 0.0
                        eventIndex = applyStateAt(parsed, 0.0)
                        lastReported = -1.0
                    } else {
                        break
                    }
                }
            }
            val finishedNaturally = gen == generation &&
                position >= parsedDuration + TAIL_SECONDS &&
                repeatMode != RepeatMode.ONE
            if (finishedNaturally) {
                // 自然播完不立即 pause+flush：缓冲里还有尾音没播出，
                // 等播放头追上已写帧数再停，上限 2 秒防挂死。
                val drainDeadline = System.nanoTime() + 2_000_000_000L
                while (gen == generation &&
                    System.nanoTime() < drainDeadline
                ) {
                    val headFrames = track.playbackHeadPosition
                        .toLong() and 0xFFFFFFFFL
                    val queued = framesWrittenTotal - headFrames
                    if (queued !in 1..(sr * 2L)) break
                    Thread.sleep(10)
                }
            }
            track.pause()
            track.flush()
            if (finishedNaturally) {
                controlExecutor.execute { handleFinishedLocked(gen) }
            }
        } catch (e: Exception) {
            if (gen == generation) {
                controlExecutor.execute {
                    if (gen != generation) return@execute
                    setAnchor(lastPosition, playing = false)
                    _state.update { it.copy(isPlaying = false) }
                    reportError("播放失败：${e.message ?: "未知错误"}")
                }
            }
        } finally {
            if (currentTrack === track) currentTrack = null
            try {
                track.stop()
            } catch (_: Exception) {
            }
            track.release()
        }
    }

    /**
     * SF2 句柄 + 音符盒句柄浮点求和软削波混音渲染一小段。
     * renderMix 抛错（native 异常/链接错误）且当时带 SF2 句柄时
     * 退音符盒续播：摘掉 SF2 路由与快照、同步状态/持久化、
     * 按当前跟踪状态补触发正在响的长音，再以纯音符盒重渲染
     * 本段，不停播、不哑。纯音符盒渲染本身失败则上抛由
     * renderLoop 报错停播（无更低回退）。
     */
    private fun renderChunk(
        buffer: ByteBuffer,
        offsetFrames: Int,
        frames: Int,
    ) {
        try {
            NativeSynth.renderMix(
                renderFontHandles, renderNoteBlockHandle,
                buffer, offsetFrames, frames,
            )
        } catch (e: Exception) {
            fallbackToNoteBlockAfterRenderFailure(e)
            NativeSynth.renderMix(
                emptyFontHandles, renderNoteBlockHandle,
                buffer, offsetFrames, frames,
            )
        } catch (e: LinkageError) {
            fallbackToNoteBlockAfterRenderFailure(e)
            NativeSynth.renderMix(
                emptyFontHandles, renderNoteBlockHandle,
                buffer, offsetFrames, frames,
            )
        }
    }

    /** renderMix 失败退音符盒（渲染/试听线程调用，见 [renderChunk]）。 */
    private fun fallbackToNoteBlockAfterRenderFailure(cause: Throwable) {
        if (renderFontHandles.isEmpty() && !useSf2()) throw cause
        val first = !sf2RenderFailed
        sf2RenderFailed = true
        soundMode = SoundMode.NOTEBLOCK
        updateRenderSnapshot()
        if (!first) return
        // 正在响的长音在 SF2 侧已丢：按跟踪的 program/CC/踏板
        // 在音符盒补触发（封顶 96+合并；计数表仍代表原
        // 保持数，不重复计数，noteOff 配对不变）。
        val parsed = _state.value.parsed
        if (parsed != null && noteBlockHandle != 0L) {
            for (channel in 0 until 16) {
                NoteBlockSynth.setPedal(
                    noteBlockHandle, channel, channelPedals[channel],
                )
                NoteBlockSynth.setModulation(
                    noteBlockHandle, channel, channelModulations[channel],
                )
            }
            retriggerActiveNotes(
                parsed, dispatchPosition, countHolds = false,
            )
        }
        controlExecutor.execute {
            if (::appContext.isInitialized) {
                prefs().edit()
                    .putString(PREF_SOUND_MODE, SoundMode.NOTEBLOCK.name)
                    .apply()
            }
            _state.update { it.copy(soundMode = SoundMode.NOTEBLOCK) }
            reportError(
                "真实乐器渲染失败，已退回音符盒继续播放：" +
                    (cause.message ?: "未知错误"),
            )
        }
    }

    // MARK: - seek chase（状态追赶 + 长音补触发）

    /** 第一个 time >= position 的事件下标（二分，events 已升序）。 */
    private fun eventIndexAt(parsed: CoreParsed, position: Double): Int {
        var lo = 0
        var hi = parsed.events.size
        while (lo < hi) {
            val mid = (lo + hi) ushr 1
            if (parsed.events[mid].time < position) lo = mid + 1
            else hi = mid
        }
        return lo
    }

    /** position 处正在响的音符（start < position < end，窗口二分）。 */
    private fun activeNotesAt(
        parsed: CoreParsed,
        position: Double,
    ): List<CoreNote> {
        val notes = parsed.notes
        if (notes.isEmpty() || position <= 0) return emptyList()
        // 第一个 start >= position 的下标为扫描终点；
        // 起点回退一个最长音符时长，保证不漏长音。
        var lo = 0
        var hi = notes.size
        while (lo < hi) {
            val mid = (lo + hi) ushr 1
            if (notes[mid].start < position) lo = mid + 1 else hi = mid
        }
        val endExclusive = lo
        val windowStart = position - maxNoteDuration
        lo = 0
        hi = endExclusive
        while (lo < hi) {
            val mid = (lo + hi) ushr 1
            if (notes[mid].start <= windowStart) lo = mid + 1
            else hi = mid
        }
        var start = lo
        if (start > 0) start -= 1
        val result = ArrayList<CoreNote>()
        for (i in start until endExclusive) {
            val note = notes[i]
            if (note.start < position && position < note.end) {
                result.add(note)
            }
        }
        return result
    }

    /** chase 快照：回放表 + 各通道弯音范围（自扫兜底时为 null）。 */
    private class ChaseSnapshot(
        val events: List<CoreEvent>,
        val bendRanges: FloatArray?,
    )

    // 单条 chase 缓存：chaseState 是 O(该时刻前事件数) 全扫，
    // AB 循环每圈在渲染线程重扫会堵音频；同曲同位置（AB 的
    // A 点、单曲循环 0 点、重复 seek 同点）直接命中。快照
    // 只读使用（bendRanges copyInto 不改原数组），可共享。
    private class CachedChase(
        val parsed: CoreParsed,
        val position: Double,
        val snapshot: ChaseSnapshot,
    )

    // 多条 LRU：单槽会被静音/移调 chase 冲掉，AB 下一圈重扫全曲
    private val chaseCache =
        java.util.Collections.synchronizedMap(
            object : LinkedHashMap<String, CachedChase>(8, 0.75f, true) {
                override fun removeEldestEntry(
                    eldest: MutableMap.MutableEntry<String, CachedChase>,
                ): Boolean = size > 8
            },
        )

    /**
     * 取 chase 快照：优先 [CoreParsed.chaseState] 转回放表，
     * 抛异常时自扫 events 兜底。
     */
    private fun chaseSnapshot(
        parsed: CoreParsed,
        position: Double,
    ): ChaseSnapshot {
        val key = System.identityHashCode(parsed).toString() +
            ":" + position
        chaseCache[key]?.let {
            if (it.parsed === parsed) return it.snapshot
        }
        val snapshot = buildChaseSnapshot(parsed, position)
        chaseCache[key] = CachedChase(parsed, position, snapshot)
        return snapshot
    }

    private fun buildChaseSnapshot(
        parsed: CoreParsed,
        position: Double,
    ): ChaseSnapshot = try {
        val states = parsed.chaseState(position)
        val events = ArrayList<CoreEvent>()
        val bendRanges = FloatArray(16) { 2f }
        for ((channel, state) in states) {
            if (channel !in 0..15) continue
            bendRanges[channel] =
                state.bendRangeSemitones.toFloat().coerceIn(0f, 24f)
            state.program?.let { program ->
                events.add(
                    CoreEvent(
                        time = position, tick = 0, kind = 0xC0,
                        channel = channel, data1 = program, data2 = 0,
                    ),
                )
            }
            for ((cc, value) in state.controls) {
                events.add(
                    CoreEvent(
                        time = position, tick = 0, kind = 0xB0,
                        channel = channel, data1 = cc, data2 = value,
                    ),
                )
            }
            events.add(
                CoreEvent(
                    time = position, tick = 0, kind = 0xE0,
                    channel = channel,
                    data1 = state.pitchBend and 0x7F,
                    data2 = (state.pitchBend shr 7) and 0x7F,
                ),
            )
        }
        ChaseSnapshot(events, bendRanges)
    } catch (_: Exception) {
        ChaseSnapshot(scanChaseEvents(parsed, position), null)
    }

    /** 自扫兜底：position 前每通道 program/CC/弯音最后值。 */
    private fun scanChaseEvents(
        parsed: CoreParsed,
        position: Double,
    ): List<CoreEvent> {
        val programs = mutableMapOf<Int, CoreEvent>()
        val controls = mutableMapOf<Pair<Int, Int>, CoreEvent>()
        val pitchWheels = mutableMapOf<Int, CoreEvent>()
        for (event in parsed.events) {
            if (event.time >= position) break
            if (event.channel !in 0..15) continue
            when (event.kind) {
                0xC0 -> programs[event.channel] = event
                0xB0 -> when (event.data1) {
                    121 -> {
                        // Reset All Controllers：清该通道此前旧值，
                        // 否则 chase 会把 121 之前的音量/踏板补回去。
                        controls.keys.removeAll {
                            it.first == event.channel
                        }
                        pitchWheels.remove(event.channel)
                    }
                    120, 123 -> Unit // 瞬时停声类，不进回放表
                    else -> controls[Pair(event.channel, event.data1)] =
                        event
                }
                0xE0 -> pitchWheels[event.channel] = event
            }
        }
        return programs.values + controls.values + pitchWheels.values
    }

    private fun resetChannelTracking() {
        for (channel in 0 until 16) {
            channelPrograms[channel] = 0
            resetChannelTrackingOne(channel)
        }
    }

    /**
     * 把合成器状态恢复到 position 处并补触发长音，返回事件下标。
     * 顺序：reset → chase 表更新跟踪 → bank → program → 通道默认
     * → 其余 CC（含踏板/音量/声像/表情/RPN）→ 弯音 → 弯音范围
     * 显式补发 → 长音补触发。
     */
    private fun applyStateAt(parsed: CoreParsed, position: Double): Int {
        if (fontHandle != 0L) NativeSynth.reset(fontHandle)
        if (noteBlockHandle != 0L) {
            NoteBlockSynth.reset(noteBlockHandle)
            invalidateNoteBlockSent()
        }
        resetChannelTracking()
        // seek/循环跳回：旧保持计数与全停标记作废，补触发
        // 按落点活跃音重新计数（延音恢复音计数见 retrigger）。
        clearHoldCounts()
        channelAllOffAt.fill(-1.0)
        val snapshot = chaseSnapshot(parsed, position)
        val chase = snapshot.events
        // 跟踪遍：先按表序更新；RPN 数据入口可能排在选择之前
        // （回放表无序），第二遍在选择为 0/0 时补应用 6/38。
        for (event in chase) trackChaseEvent(event)
        for (event in chase) {
            if (event.kind == 0xB0 && event.channel in 0..15 &&
                (event.data1 == 6 || event.data1 == 38) &&
                rpnMsb[event.channel] == 0 && rpnLsb[event.channel] == 0
            ) {
                trackRpn(event.channel, event.data1, event.data2)
            }
        }
        // 弯音范围以快照为准（比 RPN 回放推算更准），
        // 弯音半音值依赖最终范围，跟踪遍后统一重算。
        snapshot.bendRanges?.copyInto(channelBendRanges)
        for (event in chase) {
            if (event.kind == 0xE0 && event.channel in 0..15) {
                trackPitchWheel(
                    event.channel, event.data1 or (event.data2 shl 7),
                )
            }
        }
        if (useSf2()) {
            applyChaseToSf2(chase)
        } else if (noteBlockHandle != 0L) {
            for (channel in 0 until 16) {
                NoteBlockSynth.setPedal(
                    noteBlockHandle, channel, channelPedals[channel],
                )
                NoteBlockSynth.setModulation(
                    noteBlockHandle, channel, channelModulations[channel],
                )
                sendNoteBlockGain(channel)
                sendNoteBlockPan(channel)
                sendNoteBlockBend(channel, channelBends[channel])
            }
        }
        retriggerActiveNotes(parsed, position)
        // seek 落点 sostenuto 已踩着：捕获集按落点保持音
        // 近似恢复（原踩下瞬间的保持集 chase 快照拿不到，
        // 落点后新起音不被捕获，语义近似注明）。
        for (channel in 0 until 16) captureSostenutoIfDown(channel)
        return eventIndexAt(parsed, position)
    }

    /** chase 表一事件进跟踪状态（不发声）。 */
    private fun trackChaseEvent(event: CoreEvent) {
        if (event.channel !in 0..15) return
        when (event.kind) {
            0xC0 -> channelPrograms[event.channel] =
                event.data1.coerceIn(0, 127)
            0xB0 -> if (event.data1 == 121) {
                resetChannelTrackingOne(event.channel)
            } else {
                trackControl(event.channel, event.data1, event.data2)
                trackRpn(event.channel, event.data1, event.data2)
            }
            0xE0 -> trackPitchWheel(
                event.channel, event.data1 or (event.data2 shl 7),
            )
        }
    }

    private fun resetChannelTrackingOne(channel: Int) {
        channelVolumes[channel] = 100f / 127f
        channelVolumeCurves[channel] =
            (100.0 / 127.0).pow(1.6).toFloat()
        channelExpressions[channel] = 1f
        channelExpressionCurves[channel] = 1f
        channelPans[channel] = 0f
        channelBends[channel] = 0f
        channelPedals[channel] = false
        channelSostenuto[channel] = false
        channelSoftPedals[channel] = false
        channelModulations[channel] = 0f
        channelBendRanges[channel] = 2f
        rpnMsb[channel] = -1
        rpnLsb[channel] = -1
    }

    /**
     * 向 SF2 显式补发完整 RPN 0 弯音范围序列（含默认 ±2：
     * TSF reset/CC121 不保证清范围，残留上一首的 ±12 会让
     * 本首弯音幅度全错），补发后恢复跟踪的 RPN 选择状态
     * （无选择则发 127/127 空选择，防后续 CC6 误入 RPN 0）。
     */
    private fun sendBendRangeSf2(handle: Long, channel: Int) {
        val range = channelBendRanges[channel]
        NativeSynth.control(handle, channel, 101, 0)
        NativeSynth.control(handle, channel, 100, 0)
        NativeSynth.control(
            handle, channel, 6, range.toInt().coerceIn(0, 24),
        )
        NativeSynth.control(
            handle, channel, 38,
            ((range % 1f) * 100f).roundToInt().coerceIn(0, 99),
        )
        NativeSynth.control(
            handle, channel, 101,
            if (rpnMsb[channel] >= 0) rpnMsb[channel] else 127,
        )
        NativeSynth.control(
            handle, channel, 100,
            if (rpnLsb[channel] >= 0) rpnLsb[channel] else 127,
        )
    }

    /** chase 表回放到 SF2 合成器（bank 先于 program 才生效）。 */
    private fun applyChaseToSf2(chase: List<CoreEvent>) {
        val handle = fontHandle
        // CC121 必须在发 bank 之前：TSF 的 CC121 会把
        // 通道 bank 清零，放 bank/program 之后会让
        // 后续 program 落回 bank 0 选错音色。
        for (channel in 0 until 16) {
            NativeSynth.control(handle, channel, 121, 0)
        }
        for (event in chase) {
            if (event.kind == 0xB0 && event.channel in 0..15 &&
                (event.data1 == 0 || event.data1 == 32)
            ) {
                NativeSynth.control(
                    handle, event.channel, event.data1,
                    event.data2.coerceIn(0, 127),
                )
            }
        }
        for (channel in 0 until 16) {
            NativeSynth.setPreset(
                handle, channel, channelPrograms[channel], channel == 9,
            )
            // 显式恢复通道默认：tsf reset 不保证清 CC 状态，
            // 上一首结尾淡出的 CC11=0 残留会整首没声。
            // CC121 已在发 bank 前发过（见上），此处只补
            // 缩放 CC7 等默认值，不再发 121 清 bank。
            NativeSynth.control(
                handle, channel, 7, scaledVolumeValue(channel, 100),
            )
            NativeSynth.control(handle, channel, 11, 127)
            NativeSynth.control(handle, channel, 10, panCcValue(channel))
            NativeSynth.control(handle, channel, 64, 0)
            NativeSynth.control(handle, channel, 1, 0)
            NativeSynth.pitchWheel(handle, channel, 8192)
        }
        for (event in chase) {
            if (event.kind != 0xB0 || event.channel !in 0..15) continue
            // CC66/CC67 语义在 Kotlin 层（计数扣留/增益
            // 缩放已含在 scaledVolumeValue），不转发 TSF
            // 防双重处理；CC1 转发走 TSF 调制。
            when (event.data1) {
                0, 32, 66, 67, 120, 121, 123 -> continue
            }
            val value = when (event.data1) {
                7 -> scaledVolumeValue(event.channel, event.data2)
                10 -> panCcValue(event.channel)
                else -> event.data2.coerceIn(0, 127)
            }
            NativeSynth.control(
                handle, event.channel, event.data1, value,
            )
        }
        for (event in chase) {
            if (event.kind == 0xE0 && event.channel in 0..15) {
                NativeSynth.pitchWheel(
                    handle, event.channel,
                    (event.data1 or (event.data2 shl 7))
                        .coerceIn(0, 16383),
                )
            }
        }
        for (channel in 0 until 16) {
            sendBendRangeSf2(handle, channel)
        }
    }

    /** 单通道状态恢复（取消静音/solo 恢复出声时用）。 */
    private fun applyChannelStateAt(
        parsed: CoreParsed,
        channel: Int,
        position: Double,
    ) {
        val chase = chaseSnapshot(parsed, position).events
            .filter { it.channel == channel }
        if (useSf2()) {
            val handle = fontHandle
            // CC121 在发 bank 之前：TSF 的 CC121 清 bank，
            // 放后面后续 program 会落回 bank 0。
            NativeSynth.control(handle, channel, 121, 0)
            for (event in chase) {
                if (event.kind == 0xB0 &&
                    (event.data1 == 0 || event.data1 == 32)
                ) {
                    NativeSynth.control(
                        handle, channel, event.data1,
                        event.data2.coerceIn(0, 127),
                    )
                }
            }
            NativeSynth.setPreset(
                handle, channel, channelPrograms[channel], channel == 9,
            )
            NativeSynth.control(
                handle, channel, 7, scaledVolumeValue(channel, 100),
            )
            NativeSynth.control(handle, channel, 11, 127)
            NativeSynth.control(handle, channel, 10, panCcValue(channel))
            NativeSynth.control(handle, channel, 64, 0)
            NativeSynth.control(handle, channel, 1, 0)
            NativeSynth.pitchWheel(handle, channel, 8192)
            for (event in chase) {
                when {
                    event.kind == 0xB0 &&
                        event.data1 != 0 && event.data1 != 32 &&
                        event.data1 != 66 && event.data1 != 67 &&
                        event.data1 != 120 && event.data1 != 121 &&
                        event.data1 != 123 -> {
                        val value = when (event.data1) {
                            7 -> scaledVolumeValue(channel, event.data2)
                            10 -> panCcValue(channel)
                            else -> event.data2.coerceIn(0, 127)
                        }
                        NativeSynth.control(
                            handle, channel, event.data1, value,
                        )
                    }
                    event.kind == 0xE0 -> NativeSynth.pitchWheel(
                        handle, channel,
                        (event.data1 or (event.data2 shl 7))
                            .coerceIn(0, 16383),
                    )
                }
            }
            // 静音期 RPN 弯音范围只更新了跟踪、未转发 SF2，
            // 且 CC121 复位了范围：显式补发对齐跟踪。
            sendBendRangeSf2(handle, channel)
        } else if (noteBlockHandle != 0L) {
            // 静音期间踏板/CC1 事件只更新跟踪未转发，补音前同步。
            NoteBlockSynth.setPedal(
                noteBlockHandle, channel, channelPedals[channel],
            )
            NoteBlockSynth.setModulation(
                noteBlockHandle, channel, channelModulations[channel],
            )
            sendNoteBlockGain(channel)
            sendNoteBlockPan(channel)
            sendNoteBlockBend(channel, channelBends[channel])
        }
    }

    // MARK: - 事件派发与控制器跟踪

    /** 跟踪 CC7/11/10/64/66/67/1，供音符盒与缩放基准使用。 */
    private fun trackControl(channel: Int, controller: Int, value: Int) {
        when (controller) {
            7 -> {
                val fraction =
                    (value.coerceIn(0, 127) / 127f).coerceIn(0f, 1f)
                channelVolumes[channel] = fraction
                channelVolumeCurves[channel] =
                    fraction.toDouble().pow(1.6).toFloat()
            }
            11 -> {
                val fraction =
                    (value.coerceIn(0, 127) / 127f).coerceIn(0f, 1f)
                channelExpressions[channel] = fraction
                channelExpressionCurves[channel] =
                    fraction.toDouble().pow(1.6).toFloat()
            }
            10 -> channelPans[channel] =
                ((value.coerceIn(0, 127) - 64) / 64f).coerceIn(-1f, 1f)
            64 -> channelPedals[channel] = value >= 64
            66 -> channelSostenuto[channel] = value >= 64
            67 -> channelSoftPedals[channel] = value >= 64
            1 -> channelModulations[channel] =
                (value.coerceIn(0, 127) / 127f).coerceIn(0f, 1f)
        }
    }

    private fun trackPitchWheel(channel: Int, value: Int) {
        val range = channelBendRanges[channel]
        channelBends[channel] =
            ((value.coerceIn(0, 16383) - 8192) / 8192f * range)
                .coerceIn(-range, range)
    }

    /**
     * RPN 跟踪：只认 RPN 0（弯音范围，CC6 半音 + CC38 音分）。
     * NRPN（CC99/98）选择后数据入口不归 RPN，防误改弯音范围。
     */
    private fun trackRpn(channel: Int, controller: Int, value: Int) {
        when (controller) {
            101 -> rpnMsb[channel] = value
            100 -> rpnLsb[channel] = value
            99, 98 -> {
                rpnMsb[channel] = -2
                rpnLsb[channel] = -2
            }
            6 -> if (rpnMsb[channel] == 0 && rpnLsb[channel] == 0) {
                channelBendRanges[channel] =
                    value.coerceIn(0, 24).toFloat() +
                        (channelBendRanges[channel] % 1f)
            }
            38 -> if (rpnMsb[channel] == 0 && rpnLsb[channel] == 0) {
                channelBendRanges[channel] =
                    channelBendRanges[channel].toInt() +
                        value.coerceIn(0, 99) / 100f
            }
        }
    }

    /**
     * 派发一个播放事件：跟踪状态无论静音与否都更新（取消静音后
     * 乐器/音量/踏板才是对的），发声按静音/solo 与模式路由。
     * 控制器保真：踏板 CC64、选择延音 CC66（Kotlin 计数
     * 扣留）、弱音 CC67（增益减半）、调制 CC1（SF2 转发/
     * 音符盒颤音）、音量 7（缩放）、声像 10（叠用户 Pan）、
     * 表情 11、RPN 弯音范围、弯音实时作用于长音；CC120
     * 立即全停、CC123 逐音释放（踏板扣留）、CC121 复位
     * 含踏板/延音释放。半踏板（CC64 中间值）两合成器均
     * 只认开关量，按 >=64 踩下处理。0xD0/0xA0 触后
     * TinySoundFont 与音符盒均不支持，忽略。
     */
    /**
     * [mergeCount] > 1 表示 Kestrel 合并后的 noteOn（同通道
     * 同音高同力度同时刻重复音合一声部）：增益按重复数相加、
     * 封顶 8 倍，只占一个声部，密集段少丢声部。
     */
    private fun dispatch(event: CoreEvent, mergeCount: Int = 1) {
        val channel = event.channel
        if (channel !in 0..15) return
        val sostenutoWasDown = channelSostenuto[channel]
        when (event.kind) {
            0xC0 -> channelPrograms[channel] =
                event.data1.coerceIn(0, 127)
            0xB0 -> if (event.data1 == 121) {
                resetChannelTrackingOne(channel)
            } else {
                trackControl(channel, event.data1, event.data2)
                trackRpn(channel, event.data1, event.data2)
            }
            0xE0 -> trackPitchWheel(
                channel, event.data1 or (event.data2 shl 7),
            )
        }
        if (!isAudible(channel)) {
            // 静音期只更跟踪；全停时刻记下防取消静音复活。
            if (event.kind == 0xB0 &&
                (event.data1 == 120 || event.data1 == 123)
            ) {
                channelAllOffAt[channel] = event.time
            }
            return
        }
        // noteOn/noteOff 计数配对（见 noteHoldCounts）：
        // 合并组按重复数计数，noteOff 归零才转发释放。
        if (event.kind == 0x90 && event.data2 > 0) {
            val shifted = shiftedPitch(channel, event.data1)
            if (shifted < 0) return
            noteHoldCounts[channel * 128 + shifted] += mergeCount
        } else if (event.kind == 0x80 ||
            (event.kind == 0x90 && event.data2 == 0)
        ) {
            val shifted = shiftedPitch(channel, event.data1)
            if (shifted < 0) return
            if (!noteOffCounted(channel, shifted)) return
        } else if (event.kind == 0xB0) {
            when (event.data1) {
                66 -> {
                    // 选择延音 Kotlin 层语义：踩下快照保持
                    // 集，抬起释放扣留音；不转发合成器。
                    if (!sostenutoWasDown && channelSostenuto[channel]) {
                        captureSostenutoIfDown(channel)
                    } else if (sostenutoWasDown &&
                        !channelSostenuto[channel]
                    ) {
                        flushSostenutoPending(channel)
                    }
                    return
                }
                123 -> {
                    // All Notes Off：逐音 noteOff（踏板踩着
                    // 时由踏板扣留延音，与 120 立即全停
                    // 区分；旧版两模式都 soundsOff 硬停且
                    // 不清计数，后续 noteOff 误杀新音）。
                    channelAllOffAt[channel] = event.time
                    val base = channel * 128
                    for (pitch in 0 until 128) {
                        if (noteHoldCounts[base + pitch] > 0 ||
                            sostenutoPendingRelease[base + pitch]
                        ) {
                            routeNoteOff(channel, pitch)
                        }
                    }
                    clearHoldCounts(channel)
                    return
                }
                120 -> {
                    // All Sound Off：立即全停（含踏板延音），
                    // 计数清零，路由到模式 soundsOff。
                    channelAllOffAt[channel] = event.time
                    clearHoldCounts(channel)
                }
                121 -> {
                    // Reset All Controllers 含 sostenuto 抬起：
                    // 先释放扣留音，跟踪已在上方复位（含
                    // 踏板/弱音/CC1），模式路由补发默认值。
                    flushSostenutoPending(channel)
                }
            }
        }
        if (useSf2()) {
            dispatchSf2(event, mergeCount)
        } else {
            dispatchNoteBlock(event, mergeCount)
        }
    }

    private fun dispatchSf2(event: CoreEvent, mergeCount: Int = 1) {
        val handle = fontHandle
        val channel = event.channel
        when (event.kind) {
            0x90 -> {
                val shifted = shiftedPitch(channel, event.data1)
                if (shifted >= 0) {
                    if (event.data2 > 0) {
                        NativeSynth.noteOn(
                            handle, channel, shifted,
                            mergedSf2Velocity(event.data2, mergeCount),
                        )
                    } else {
                        NativeSynth.noteOff(handle, channel, shifted)
                    }
                }
            }
            0x80 -> {
                val shifted = shiftedPitch(channel, event.data1)
                if (shifted >= 0) {
                    NativeSynth.noteOff(handle, channel, shifted)
                }
            }
            0xC0 -> NativeSynth.setPreset(
                handle, channel, event.data1.coerceIn(0, 127),
                channel == 9,
            )
            0xB0 -> {
                if (event.data1 == 67) {
                    // 弱音踏板 Kotlin 层缩放（scaledVolumeValue
                    // 已含因子），不转发 TSF 防双重处理。
                    refreshChannelVolume(channel)
                    return
                }
                if (event.data1 == 121) {
                    // 曲中 CC121 不转发 TSF：TSF 的 121 会把
                    // 通道 bank 清零，后续 program 落回
                    // bank 0 选错音色（本层不跟踪 bank，
                    // 无从补发）。121 的复位语义逐项显式
                    // 补发：踏板/CC1 清零（TSF 本也不保证
                    // 清踏板）、表情回满、缩放 CC7 与叠
                    // 用户 Pan 的 CC10、弯音范围对齐跟踪
                    // 的 ±2、RPN1 调音回零后空选择收尾。
                    NativeSynth.control(handle, channel, 64, 0)
                    NativeSynth.control(handle, channel, 1, 0)
                    NativeSynth.control(handle, channel, 11, 127)
                    NativeSynth.control(
                        handle, channel, 7,
                        scaledVolumeValue(channel, 100),
                    )
                    NativeSynth.control(
                        handle, channel, 10, panCcValue(channel),
                    )
                    sendBendRangeSf2(handle, channel)
                    NativeSynth.control(handle, channel, 101, 0)
                    NativeSynth.control(handle, channel, 100, 1)
                    NativeSynth.control(handle, channel, 6, 64)
                    NativeSynth.control(handle, channel, 38, 0)
                    NativeSynth.control(handle, channel, 101, 127)
                    NativeSynth.control(handle, channel, 100, 127)
                } else {
                    NativeSynth.control(
                        handle, channel, event.data1,
                        when (event.data1) {
                            7 -> scaledVolumeValue(
                                channel, event.data2,
                            )
                            10 -> panCcValue(channel)
                            else -> event.data2.coerceIn(0, 127)
                        },
                    )
                }
            }
            0xE0 -> NativeSynth.pitchWheel(
                handle, channel,
                (event.data1 or (event.data2 shl 7)).coerceIn(0, 16383),
            )
            // 0xD0/0xA0 触后：TinySoundFont 不支持，忽略
        }
    }

    private fun dispatchNoteBlock(
        event: CoreEvent,
        mergeCount: Int = 1,
    ) {
        if (noteBlockHandle == 0L) return
        val channel = event.channel
        when (event.kind) {
            0x90 -> if (event.data2 > 0) {
                noteBlockNoteOn(
                    channel, event.data1, event.data2,
                    gainMultiplier = minOf(mergeCount, 8).toFloat(),
                )
            } else {
                val shifted = shiftedPitch(channel, event.data1)
                if (shifted >= 0) {
                    NoteBlockSynth.noteOff(
                        noteBlockHandle, channel, shifted,
                    )
                }
            }
            // 0x80 长音释放（鼓件触发式不截断由 native 处理）；
            // 忽略 noteOff 会让长音按触发包络衰减完就没声。
            0x80 -> {
                val shifted = shiftedPitch(channel, event.data1)
                if (shifted >= 0) {
                    NoteBlockSynth.noteOff(
                        noteBlockHandle, channel, shifted,
                    )
                }
            }
            0xB0 -> when (event.data1) {
                // CC123 已在 dispatch 逐音释放（踏板扣留），
                // 这里只剩 CC120 立即全停。
                120 -> NoteBlockSynth.soundsOff(
                    noteBlockHandle, channel,
                )
                64 -> NoteBlockSynth.setPedal(
                    noteBlockHandle, channel, event.data2 >= 64,
                )
                // CC7/CC11/CC67 实时作用于正在响的长音
                // （67 弱音因子已含在 effectiveNoteBlockGain）
                7, 11, 67 -> sendNoteBlockGain(channel)
                10 -> sendNoteBlockPan(channel)
                1 -> NoteBlockSynth.setModulation(
                    noteBlockHandle, channel,
                    channelModulations[channel],
                )
                121 -> {
                    NoteBlockSynth.setPedal(
                        noteBlockHandle, channel, false,
                    )
                    NoteBlockSynth.setModulation(
                        noteBlockHandle, channel, 0f,
                    )
                    sendNoteBlockGain(channel)
                    sendNoteBlockPan(channel)
                    sendNoteBlockBend(channel, 0f)
                }
            }
            0xE0 -> sendNoteBlockBend(
                channel, channelBends[channel],
            )
            // 0xC0 只更新跟踪（乐器在 noteOn 时按 program 映射）
            // 0xD0/0xA0 触后不支持，忽略
        }
    }

    // MARK: - 音频焦点与前台服务

    /**
     * 请求音频焦点。请求对象只建一份复用，防监听器泄漏与重复回调。
     * duck：系统自动压低时不回调；收到 CAN_DUCK 说明系统未自动
     * duck，手动压到 20%，GAIN 恢复，不改用户主音量。
     */
    private fun requestAudioFocus(): Boolean {
        if (!::appContext.isInitialized) return false
        val audioManager = appContext.getSystemService(
            Context.AUDIO_SERVICE,
        ) as AudioManager
        val request = audioFocusRequest ?: AudioFocusRequest.Builder(
            AudioManager.AUDIOFOCUS_GAIN,
        )
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                    .build(),
            )
            .setWillPauseWhenDucked(false)
            .setOnAudioFocusChangeListener { change ->
                when (change) {
                    AudioManager.AUDIOFOCUS_LOSS -> {
                        resumeOnFocusGain.set(false)
                        duckFactor = 1f
                        pauseGamePreview()
                        pause(manual = false)
                    }
                    AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> {
                        // 待自动播算想播、中断后恢复；
                        // 暂停态加载中不算，焦点回来
                        // 不擅自开播。
                        resumeOnFocusGain.set(wantsPlayback)
                        pauseGamePreview()
                        pause(manual = false)
                    }
                    AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> {
                        duckFactor = 0.2f
                        controlExecutor.execute {
                            postSynthOp { refreshAllChannelVolumes() }
                        }
                    }
                    AudioManager.AUDIOFOCUS_GAIN -> {
                        if (duckFactor != 1f) {
                            duckFactor = 1f
                            controlExecutor.execute {
                                postSynthOp { refreshAllChannelVolumes() }
                            }
                        }
                        if (resumeOnFocusGain.getAndSet(false)) play()
                    }
                }
            }
            .build()
            .also { audioFocusRequest = it }
        return audioManager.requestAudioFocus(request) ==
            AudioManager.AUDIOFOCUS_REQUEST_GRANTED
    }

    private fun abandonAudioFocus() {
        resumeOnFocusGain.set(false)
        duckFactor = 1f
        val request = audioFocusRequest ?: return
        if (!::appContext.isInitialized) return
        val audioManager = appContext.getSystemService(
            Context.AUDIO_SERVICE,
        ) as AudioManager
        audioManager.abandonAudioFocusRequest(request)
        audioFocusRequest = null
    }

    private fun startForegroundService() {
        try {
            ContextCompat.startForegroundService(
                appContext,
                Intent(appContext, CorePlaybackService::class.java),
            )
        } catch (_: Exception) {
            // 后台启动限制等情况下忽略：服务已在跑时其观察者
            // 会自己同步状态；未在跑时下次前台开播再拉起。
        }
    }

    /** 耳机拔出等 becoming-noisy 时暂停，由服务广播接收器调用。 */
    fun onBecomingNoisy() {
        // 拔耳机暂停不自动恢复。
        resumeOnFocusGain.set(false)
        pause(manual = false)
    }
}
