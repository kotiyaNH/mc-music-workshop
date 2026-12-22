package ci.kz.kotiya.midiplayer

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
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch

/**
 * 前台播放服务：媒体通知 + MediaSession（锁屏/耳机控制）。
 * 真正的播放状态在 PlayerEngine，这里只负责把状态同步到系统。
 */
class PlaybackService : Service() {
    private lateinit var mediaSession: MediaSession
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private var observeJob: Job? = null
    private var noisyReceiver: BroadcastReceiver? = null
    private var lastNotifiedKey: String = ""

    override fun onCreate() {
        super.onCreate()
        PlayerEngine.init(this)
        createChannel()
        mediaSession = MediaSession(this, "MIDIPlayerSession").apply {
            setCallback(object : MediaSession.Callback() {
                override fun onPlay() = PlayerEngine.play()
                override fun onPause() = PlayerEngine.pause()
                override fun onSkipToNext() = PlayerEngine.next()
                override fun onSkipToPrevious() = PlayerEngine.previous()
                override fun onSeekTo(pos: Long) =
                    PlayerEngine.seekTo(pos.toDouble() / 1000.0)
                override fun onStop() = PlayerEngine.pause()
            })
            isActive = true
        }
        noisyReceiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                PlayerEngine.onBecomingNoisy()
            }
        }
        registerReceiver(
            noisyReceiver,
            IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY),
        )
        // 先用当前状态起前台，避免 startForegroundService 超时
        startForegroundCompat(buildNotification(PlayerEngine.state.value))
        observeJob = scope.launch {
            PlayerEngine.state.collect { state -> syncSystem(state) }
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_PLAY -> PlayerEngine.play()
            ACTION_PAUSE -> PlayerEngine.pause()
            ACTION_NEXT -> PlayerEngine.next()
            ACTION_PREVIOUS -> PlayerEngine.previous()
            ACTION_STOP -> {
                PlayerEngine.pause()
                stopSelf()
            }
            ACTION_REFRESH -> syncSystem(PlayerEngine.state.value, force = true)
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

    private fun syncSystem(state: PlayerState, force: Boolean = false) {
        val song = state.currentSong
        if (song == null) {
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return
        }
        mediaSession.setMetadata(
            MediaMetadata.Builder()
                .putString(MediaMetadata.METADATA_KEY_TITLE, song.title)
                .putString(MediaMetadata.METADATA_KEY_ARTIST, "MIDI 播放器")
                .putLong(
                    MediaMetadata.METADATA_KEY_DURATION,
                    (state.duration * 1000).toLong(),
                )
                .build()
        )
        val playbackState = if (state.isPlaying) {
            PlaybackState.STATE_PLAYING
        } else {
            PlaybackState.STATE_PAUSED
        }
        mediaSession.setPlaybackState(
            PlaybackState.Builder()
                .setActions(
                    PlaybackState.ACTION_PLAY or
                        PlaybackState.ACTION_PAUSE or
                        PlaybackState.ACTION_PLAY_PAUSE or
                        PlaybackState.ACTION_SKIP_TO_NEXT or
                        PlaybackState.ACTION_SKIP_TO_PREVIOUS or
                        PlaybackState.ACTION_SEEK_TO or
                        PlaybackState.ACTION_STOP
                )
                .setState(
                    playbackState,
                    (PlayerEngine.positionNow() * 1000).toLong(),
                    if (state.isPlaying) state.rate else 0f,
                )
                .build()
        )
        // 通知只在曲目/播放状态变化时刷新，避免进度更新刷屏
        val key = "${song.id}|${state.isPlaying}"
        if (force || key != lastNotifiedKey) {
            lastNotifiedKey = key
            val manager =
                getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            manager.notify(NOTIFICATION_ID, buildNotification(state))
        }
    }

    private fun buildNotification(state: PlayerState): Notification {
        val openIntent = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP
            },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        fun actionIntent(action: String, requestCode: Int): PendingIntent =
            PendingIntent.getService(
                this,
                requestCode,
                Intent(this, PlaybackService::class.java).setAction(action),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        val builder = Notification.Builder(this, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.ic_media_play)
            .setContentTitle(state.currentSong?.title ?: "MIDI 播放器")
            .setContentText(
                if (state.isPlaying) "正在播放" else "已暂停"
            )
            .setContentIntent(openIntent)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setOngoing(state.isPlaying)
            .addAction(
                Notification.Action.Builder(
                    android.R.drawable.ic_media_previous,
                    "上一首",
                    actionIntent(ACTION_PREVIOUS, 1),
                ).build()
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
                }
            )
            .addAction(
                Notification.Action.Builder(
                    android.R.drawable.ic_media_next,
                    "下一首",
                    actionIntent(ACTION_NEXT, 4),
                ).build()
            )
            .setStyle(
                Notification.MediaStyle()
                    .setMediaSession(mediaSession.sessionToken)
                    .setShowActionsInCompactView(0, 1, 2)
            )
        return builder.build()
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
        val manager =
            getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (manager.getNotificationChannel(CHANNEL_ID) == null) {
            manager.createNotificationChannel(
                NotificationChannel(
                    CHANNEL_ID,
                    "播放控制",
                    NotificationManager.IMPORTANCE_LOW,
                ).apply {
                    description = "MIDI 播放的媒体控制通知"
                    setShowBadge(false)
                }
            )
        }
    }

    companion object {
        private const val CHANNEL_ID = "midi_playback"
        private const val NOTIFICATION_ID = 1001
        private const val ACTION_PLAY = "ci.kz.kotiya.midiplayer.PLAY"
        private const val ACTION_PAUSE = "ci.kz.kotiya.midiplayer.PAUSE"
        private const val ACTION_NEXT = "ci.kz.kotiya.midiplayer.NEXT"
        private const val ACTION_PREVIOUS = "ci.kz.kotiya.midiplayer.PREVIOUS"
        private const val ACTION_STOP = "ci.kz.kotiya.midiplayer.STOP"
        private const val ACTION_REFRESH = "ci.kz.kotiya.midiplayer.REFRESH"

        /** 状态变化后请服务刷新通知/MediaSession；服务没在跑就忽略。 */
        fun refresh(context: Context) {
            if (!PlayerEngine.isInitialized) return
            if (PlayerEngine.state.value.currentSong == null) return
            try {
                context.startService(
                    Intent(context, PlaybackService::class.java)
                        .setAction(ACTION_REFRESH)
                )
            } catch (_: Exception) {
                // 后台启动限制等情况下忽略，服务观察者会自己同步
            }
        }

        fun stop(context: Context) {
            try {
                context.stopService(Intent(context, PlaybackService::class.java))
            } catch (_: Exception) {
            }
        }
    }
}
