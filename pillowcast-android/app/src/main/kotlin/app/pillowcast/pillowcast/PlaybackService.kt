package app.pillowcast.pillowcast

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.net.wifi.WifiManager
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.os.SystemClock

// Keeps a video's sound playing with the screen off or another app open, with controls on the
// lock screen and in a notification. Runs only while the player is open and playing or paused by
// hand: the app stops it when the player closes or the sleep timer ends.
class PlaybackService : Service() {
    data class State(
        val title: String,
        val subtitle: String,
        val playing: Boolean,
        // Playing, loading, or counting down to the next episode: the phone mustn't doze off yet.
        val busy: Boolean,
        val positionMs: Long,
        val durationMs: Long,
        val timerActive: Boolean,
    )

    companion object {
        private const val CHANNEL = "playback"
        private const val NOTIFICATION_ID = 7
        private const val EXTRA_ACTION = "action"

        // Sends lock-screen and notification buttons to the player: play, pause, back, forward, snooze, seek:<ms>.
        var onAction: ((String) -> Unit)? = null
        private var instance: PlaybackService? = null
        private var pending: State? = null

        val isRunning: Boolean get() = instance != null

        // Starts the service, or updates it. Returns false when Android won't start it (the app is in
        // the background on Android 12 and later).
        fun update(context: Context, state: State): Boolean {
            instance?.let {
                it.apply(state)
                return true
            }
            pending = state
            return try {
                val intent = Intent(context, PlaybackService::class.java)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) context.startForegroundService(intent) else context.startService(intent)
                true
            } catch (e: Exception) {
                pending = null
                false
            }
        }

        fun stop(context: Context) {
            pending = null
            // One that hasn't shown its notification yet stops itself once it has: Android ends an app that skips that.
            if (instance?.started != true) return
            // From here on it's going away, so the next update starts a new one.
            instance = null
            context.stopService(Intent(context, PlaybackService::class.java))
        }
    }

    private lateinit var session: MediaSession
    private var state = State("Pillowcast", "", false, false, 0, 0, false)
    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null
    private var started = false

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        instance = this
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(CHANNEL, "Playback", NotificationManager.IMPORTANCE_LOW)
            channel.description = "Controls for the video playing with the screen off"
            channel.setShowBadge(false)
            getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
        }
        session = MediaSession(this, "Pillowcast")
        session.setCallback(object : MediaSession.Callback() {
            override fun onPlay() = send("play")
            override fun onPause() = send("pause")
            override fun onRewind() = send("back")
            override fun onFastForward() = send("forward")
            override fun onSkipToPrevious() = send("back")
            override fun onSkipToNext() = send("forward")
            override fun onSeekTo(pos: Long) = send("seek:$pos")
            override fun onCustomAction(action: String, extras: android.os.Bundle?) = send(action)
        })
        session.setSessionActivity(openApp())
        session.isActive = true
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        instance = this
        intent?.getStringExtra(EXTRA_ACTION)?.let { send(it) }
        pending?.let {
            pending = null
            apply(it)
        }
        if (!started) {
            // Stopped before it got going. Android still insists on seeing the notification first.
            apply(state)
            // Unless another start is already on its way.
            if (stopSelfResult(startId)) instance = null
        }
        return START_NOT_STICKY
    }

    // Swiping Pillowcast away from recent apps ends playback.
    override fun onTaskRemoved(rootIntent: Intent?) {
        send("pause")
        instance = null
        stopSelf()
    }

    override fun onDestroy() {
        if (instance === this) instance = null
        holdLocks(false)
        session.isActive = false
        session.release()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) stopForeground(STOP_FOREGROUND_REMOVE) else @Suppress("DEPRECATION") stopForeground(true)
        super.onDestroy()
    }

    private fun send(action: String) {
        onAction?.invoke(action)
    }

    fun apply(new: State) {
        state = new
        session.setMetadata(
            MediaMetadata.Builder()
                .putString(MediaMetadata.METADATA_KEY_TITLE, new.title)
                .putString(MediaMetadata.METADATA_KEY_ARTIST, new.subtitle)
                .putLong(MediaMetadata.METADATA_KEY_DURATION, new.durationMs)
                .build()
        )
        var actions = PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or PlaybackState.ACTION_PLAY_PAUSE or
            PlaybackState.ACTION_REWIND or PlaybackState.ACTION_FAST_FORWARD
        if (new.durationMs > 0) actions = actions or PlaybackState.ACTION_SEEK_TO
        val playback = PlaybackState.Builder()
            .setActions(actions)
            .setState(
                if (new.playing) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED,
                new.positionMs,
                if (new.playing) 1f else 0f,
                SystemClock.elapsedRealtime(),
            )
        if (new.timerActive) {
            playback.addCustomAction(PlaybackState.CustomAction.Builder("snooze", "15 more minutes", R.drawable.ic_snooze).build())
        }
        session.setPlaybackState(playback.build())
        holdLocks(new.busy)

        val notification = notification(new)
        if (!started) {
            started = true
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
        } else {
            getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, notification)
        }
    }

    private fun notification(s: State): Notification {
        val b = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) Notification.Builder(this, CHANNEL)
        else @Suppress("DEPRECATION") Notification.Builder(this)
        b.setSmallIcon(R.drawable.ic_stat_moon)
            .setContentTitle(s.title)
            .setContentText(s.subtitle)
            .setContentIntent(openApp())
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setOngoing(s.playing)
            .setShowWhen(false)
        @Suppress("DEPRECATION")
        b.addAction(Notification.Action.Builder(R.drawable.ic_replay_10, "Back 10 seconds", button("back", 1)).build())
        @Suppress("DEPRECATION")
        b.addAction(
            if (s.playing) Notification.Action.Builder(R.drawable.ic_pause, "Pause", button("pause", 2)).build()
            else Notification.Action.Builder(R.drawable.ic_play, "Play", button("play", 3)).build()
        )
        val compact = mutableListOf(0, 1)
        if (s.timerActive) {
            @Suppress("DEPRECATION")
            b.addAction(Notification.Action.Builder(R.drawable.ic_snooze, "15 more minutes", button("snooze", 4)).build())
            compact.add(2)
        }
        b.setStyle(Notification.MediaStyle().setMediaSession(session.sessionToken).setShowActionsInCompactView(*compact.toIntArray()))
        return b.build()
    }

    private fun button(action: String, code: Int): PendingIntent =
        PendingIntent.getService(
            this, code,
            Intent(this, PlaybackService::class.java).putExtra(EXTRA_ACTION, action),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )

    private fun openApp(): PendingIntent =
        PendingIntent.getActivity(
            this, 0,
            Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )

    // While busy: keeps the processor and Wi-Fi awake, so the stream doesn't stall with the screen off.
    private fun holdLocks(on: Boolean) {
        if (on) {
            if (wakeLock == null) {
                wakeLock = (getSystemService(Context.POWER_SERVICE) as PowerManager)
                    .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "Pillowcast:playback")
                    .apply { setReferenceCounted(false) }
            }
            if (wifiLock == null) {
                @Suppress("DEPRECATION")
                wifiLock = (applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager)
                    .createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "Pillowcast:playback")
                    .apply { setReferenceCounted(false) }
            }
            // A sleep timer ends long before this; it's a backstop if something goes wrong.
            wakeLock?.acquire(6 * 60 * 60 * 1000L)
            wifiLock?.acquire()
        } else {
            wakeLock?.takeIf { it.isHeld }?.release()
            wifiLock?.takeIf { it.isHeld }?.release()
        }
    }
}
