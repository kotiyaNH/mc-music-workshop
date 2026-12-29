package ci.kz.kotiya.midiplayer.core2

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.media.AudioManager
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import android.os.IBinder
import ci.kz.kotiya.midiplayer.MainActivity
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch

/**
 * core2 前台播放服务：媒体通知 + MediaSession（锁屏/耳机控制）。
 * 真正的播放状态在 [CorePlayer]，这里只负责把状态同步到系统。
 *
 * 集成注意：AndroidManifest 现登记的是旧 `.PlaybackService`，
 * 切换 core2 时需把该行改为 `.core2.CorePlaybackService`
 * （foregroundServiceType="mediaPlayback" 不变）。
 * 通知渠道/ID 与旧服务相同，切换时不产生重复通知。
 */
class CorePlaybackService : Service() {
    private lateinit var mediaSession: MediaSession
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private var observeJob: Job? = null
    private var noisyReceiver: BroadcastReceiver? = null
    private var lastNotifiedKey: String = ""

    override fun onCreate() {
        super.onCreate()
        synchronized(stateLock) {
            running = true
            stopRequested = false
        }
        CorePlayer.init(this)
        createChannel()
        mediaSession = MediaSession(this, "MIDIPlayerSession").apply {
            setCallback(object : MediaSession.Callback() {
                // STOP 闩锁后（服务销毁前）锁屏/耳机回调不许复活播放。
                override fun onPlay() {
                    if (!stopRequested) CorePlayer.play()
                }
                override fun onPause() = CorePlayer.pause()
                override fun onSkipToNext() {
                    if (!stopRequested) CorePlayer.next()
                }
                override fun onSkipToPrevious() {
                    if (!stopRequested) CorePlayer.previous()
                }
                override fun onSeekTo(pos: Long) {
                    if (!stopRequested) {
                        CorePlayer.seekTo(pos.toDouble() / 1000.0)
                    }
                }
                override fun onStop() = requestStop()
            })
            isActive = true
        }
        noisyReceiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                CorePlayer.onBecomingNoisy()
            }
        }
        registerReceiver(
            noisyReceiver,
            IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY),
        )
        // 先用当前状态起前台，避免 startForegroundService 超时。
        startForegroundCompat(buildNotification(CorePlayer.state.value))
        observeJob = scope.launch {
            CorePlayer.state.collect { state -> syncSystem(state) }
        }
    }

    override fun onStartCommand(
        intent: Intent?,
        flags: Int,
        startId: Int,
    ): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                requestStop()
                // STOP 后不许 sticky 复活。
                return START_NOT_STICKY
            }
            // null action：开播时 startForegroundService 显式拉起，
            // 或 START_STICKY 被系统重启后恢复。只有这条路径
            // 解除 STOP 闩锁；ACTION_REFRESH 永远不解除、不复活。
            null -> {
                synchronized(stateLock) { stopRequested = false }
                val state = CorePlayer.state.value
                if (state.currentTrack == null) {
                    syncSystem(state, force = true)
                    return START_NOT_STICKY
                }
                // stopSelf 后同实例被重新拉起时前台状态可能已撤，
                // 重新 startForeground 满足 startForegroundService 约束。
                startForegroundCompat(buildNotification(state))
                syncSystem(state, force = true)
            }
            else -> {
                // STOP 后排队的 PLAY/NEXT/REFRESH 等一律丢弃，
                // 不被迟到的 refresh/通知动作复活。
                if (stopRequested) return START_NOT_STICKY
                when (intent?.action) {
                    ACTION_PLAY -> CorePlayer.play()
                    ACTION_PAUSE -> CorePlayer.pause()
                    ACTION_NEXT -> CorePlayer.next()
                    ACTION_PREVIOUS -> CorePlayer.previous()
                    ACTION_REFRESH -> syncSystem(
                        CorePlayer.state.value, force = true,
                    )
                }
            }
        }
        return START_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? = null

    // 划掉任务即停：主播放暂停自停、游戏预览全停，
    // 不留后台出声（stopWithTask 同步登记）。
    override fun onTaskRemoved(rootIntent: Intent?) {
        CorePlayer.stopGamePreview()
        requestStop()
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        // 销毁兜底：无论经哪条路径停服务，都暂停主
        // 播放并停预览，不靠 requestStop 先行。
        CorePlayer.pause()
        CorePlayer.stopGamePreview()
        synchronized(stateLock) {
            running = false
            // 销毁后 refresh 不许 startService 把服务拉回来；
            // 下次开播经 onCreate/null action 解除闩锁。
            stopRequested = true
        }
        observeJob?.cancel()
        scope.cancel()
        noisyReceiver?.let {
            try {
                unregisterReceiver(it)
            } catch (_: Exception) {
            }
        }
        mediaSession.isActive = false
        mediaSession.release()
        super.onDestroy()
    }

    /** STOP：上闩锁、暂停、自停；之后 refresh/回调都不复活。 */
    private fun requestStop() {
        synchronized(stateLock) { stopRequested = true }
        CorePlayer.pause()
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    private fun syncSystem(state: CorePlayerState, force: Boolean = false) {
        // STOP 后观察者迟到的状态投递不许再刷通知复活。
        if (stopRequested) return
        val track = state.currentTrack
        if (track == null) {
            synchronized(stateLock) { stopRequested = true }
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return
        }
        mediaSession.setMetadata(
            MediaMetadata.Builder()
                .putString(
                    MediaMetadata.METADATA_KEY_TITLE,
                    state.currentDisplayTitle
                        ?: CoreLibrary.stripHashPrefix(track.title)
                        ?: "未命名曲目",
                )
                .putString(MediaMetadata.METADATA_KEY_ARTIST, "MC音乐工坊")
                .putLong(
                    MediaMetadata.METADATA_KEY_DURATION,
                    (state.duration * 1000).toLong(),
                )
                .build(),
        )
        mediaSession.setPlaybackState(
            PlaybackState.Builder()
                .setActions(
                    PlaybackState.ACTION_PLAY or
                        PlaybackState.ACTION_PAUSE or
                        PlaybackState.ACTION_PLAY_PAUSE or
                        PlaybackState.ACTION_SKIP_TO_NEXT or
                        PlaybackState.ACTION_SKIP_TO_PREVIOUS or
                        PlaybackState.ACTION_SEEK_TO or
                        PlaybackState.ACTION_STOP,
                )
                .setState(
                    if (state.isPlaying) {
                        PlaybackState.STATE_PLAYING
                    } else {
                        PlaybackState.STATE_PAUSED
                    },
                    (CorePlayer.positionNow() * 1000).toLong(),
                    if (state.isPlaying) state.rate else 0f,
                )
                .build(),
        )
        // 通知只在曲目/播放状态变化时刷新，避免进度更新刷屏。
        val key = "${track.id}|${state.isPlaying}|" +
            state.currentDisplayTitle
        if (force || key != lastNotifiedKey) {
            lastNotifiedKey = key
            val manager = getSystemService(
                Context.NOTIFICATION_SERVICE,
            ) as NotificationManager
            manager.notify(NOTIFICATION_ID, buildNotification(state))
        }
    }

    private fun buildNotification(state: CorePlayerState): Notification {
        val openIntent = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP
            },
            PendingIntent.FLAG_UPDATE_CURRENT or
                PendingIntent.FLAG_IMMUTABLE,
        )
        fun actionIntent(action: String, requestCode: Int): PendingIntent =
            PendingIntent.getService(
                this,
                requestCode,
                Intent(this, CorePlaybackService::class.java)
                    .setAction(action),
                PendingIntent.FLAG_UPDATE_CURRENT or
                    PendingIntent.FLAG_IMMUTABLE,
            )
        return Notification.Builder(this, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.ic_media_play)
            .setContentTitle(
                state.currentDisplayTitle
                    ?: state.currentTrack?.let {
                        CoreLibrary.stripHashPrefix(it.title)
                    }
                    ?: "MC音乐工坊",
            )
            .setContentText(if (state.isPlaying) "正在播放" else "已暂停")
            .setContentIntent(openIntent)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setOngoing(state.isPlaying)
            .addAction(
                Notification.Action.Builder(
                    android.R.drawable.ic_media_previous,
                    "上一首",
                    actionIntent(ACTION_PREVIOUS, 1),
                ).build(),
            )
            .addAction(
                if (state.isPlaying) {
                    Notification.Action.Builder(
                        android.R.drawable.ic_media_pause,
                        "暂停",
                        actionIntent(ACTION_PAUSE, 2),
                    ).build()
                } else {
                    Notification.Action.Builder(
                        android.R.drawable.ic_media_play,
                        "播放",
                        actionIntent(ACTION_PLAY, 3),
                    ).build()
                },
            )
            .addAction(
                Notification.Action.Builder(
                    android.R.drawable.ic_media_next,
                    "下一首",
                    actionIntent(ACTION_NEXT, 4),
                ).build(),
            )
            .setStyle(
                Notification.MediaStyle()
                    .setMediaSession(mediaSession.sessionToken)
                    .setShowActionsInCompactView(0, 1, 2),
            )
            .build()
    }

    private fun startForegroundCompat(notification: Notification) {
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK,
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun createChannel() {
        val manager = getSystemService(
            Context.NOTIFICATION_SERVICE,
        ) as NotificationManager
        if (manager.getNotificationChannel(CHANNEL_ID) == null) {
            manager.createNotificationChannel(
                NotificationChannel(
                    CHANNEL_ID,
                    "播放控制",
                    NotificationManager.IMPORTANCE_LOW,
                ).apply {
                    description = "MC音乐工坊播放控制"
                    setShowBadge(false)
                },
            )
        }
    }

    companion object {
        // 与旧 PlaybackService 相同，切换引擎时通知不重复。
        private const val CHANNEL_ID = "midi_playback"
        private const val NOTIFICATION_ID = 1001
        private const val ACTION_PLAY = "ci.kz.kotiya.midiplayer.PLAY"
        private const val ACTION_PAUSE = "ci.kz.kotiya.midiplayer.PAUSE"
        private const val ACTION_NEXT = "ci.kz.kotiya.midiplayer.NEXT"
        private const val ACTION_PREVIOUS =
            "ci.kz.kotiya.midiplayer.PREVIOUS"
        private const val ACTION_STOP = "ci.kz.kotiya.midiplayer.STOP"
        private const val ACTION_REFRESH =
            "ci.kz.kotiya.midiplayer.REFRESH"

        // 运行闩锁：refresh 只向运行中的服务投递。检查与
        // startService 同锁，避免与 onDestroy/STOP 竞态复活。
        private val stateLock = Any()
        @Volatile private var running = false
        @Volatile private var stopRequested = false

        /**
         * 状态变化后请服务刷新通知/MediaSession。
         * 服务没在跑或已 STOP 就忽略，绝不 startService 复活它；
         * 重新拉起只走开播的 startForegroundService。
         */
        fun refresh(context: Context) {
            if (!CorePlayer.isInitialized) return
            if (CorePlayer.state.value.currentTrack == null) return
            synchronized(stateLock) {
                if (!running || stopRequested) return
                try {
                    context.startService(
                        Intent(context, CorePlaybackService::class.java)
                            .setAction(ACTION_REFRESH),
                    )
                } catch (_: Exception) {
                    // 后台启动限制等情况下忽略，服务观察者会自己同步
                }
            }
        }

        fun stop(context: Context) {
            synchronized(stateLock) { stopRequested = true }
            try {
                context.stopService(
                    Intent(context, CorePlaybackService::class.java),
                )
            } catch (_: Exception) {
            }
        }
    }
}
