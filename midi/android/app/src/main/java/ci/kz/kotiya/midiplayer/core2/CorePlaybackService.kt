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
        CorePlayer.init(this)
        createChannel()
        mediaSession = MediaSession(this, "MIDIPlayerSession").apply {
            setCallback(object : MediaSession.Callback() {
                override fun onPlay() = CorePlayer.play()
                override fun onPause() = CorePlayer.pause()
                override fun onSkipToNext() = CorePlayer.next()
                override fun onSkipToPrevious() = CorePlayer.previous()
                override fun onSeekTo(pos: Long) =
                    CorePlayer.seekTo(pos.toDouble() / 1000.0)
                override fun onStop() = CorePlayer.pause()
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
            ACTION_PLAY -> CorePlayer.play()
            ACTION_PAUSE -> CorePlayer.pause()
            ACTION_NEXT -> CorePlayer.next()
            ACTION_PREVIOUS -> CorePlayer.previous()
            ACTION_STOP -> {
                CorePlayer.pause()
                stopSelf()
            }
            ACTION_REFRESH -> syncSystem(CorePlayer.state.value, force = true)
            // null action：START_STICKY 被系统重启后恢复，
            // 按当前状态同步（无曲目时 syncSystem 会自停）。
            null -> syncSystem(CorePlayer.state.value, force = true)
        }
        return START_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onDestroy() {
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

    private fun syncSystem(state: CorePlayerState, force: Boolean = false) {
        val track = state.currentTrack
        if (track == null) {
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

        /** 状态变化后请服务刷新通知/MediaSession；服务没在跑就忽略。 */
        fun refresh(context: Context) {
            if (!CorePlayer.isInitialized) return
            if (CorePlayer.state.value.currentTrack == null) return
            try {
                context.startService(
                    Intent(context, CorePlaybackService::class.java)
                        .setAction(ACTION_REFRESH),
                )
            } catch (_: Exception) {
                // 后台启动限制等情况下忽略，服务观察者会自己同步
            }
        }

        fun stop(context: Context) {
            try {
                context.stopService(
                    Intent(context, CorePlaybackService::class.java),
                )
            } catch (_: Exception) {
            }
        }
    }
}
