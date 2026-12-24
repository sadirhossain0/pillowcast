package app.pillowcast.pillowcast.player

import android.content.Context
import androidx.compose.runtime.snapshotFlow
import app.pillowcast.pillowcast.PlaybackService
import app.pillowcast.pillowcast.ShakeDetector
import app.pillowcast.pillowcast.core.Prefs
import app.pillowcast.pillowcast.core.SleepMode
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
import kotlin.math.abs

/**
 * Phones: keeps a video's sound playing with the screen off or another app open, with controls on the lock screen.
 * Mirrors the player into Android's playback service, which runs only while the player is open, and not once the
 * sleep timer has ended playback. Also listens for the shake that adds time to the sleep timer.
 */
class BackgroundPlayback(private val context: Context, private val c: PlayerController, scope: CoroutineScope) {
    private val shake = ShakeDetector(context) { handle("shake") }
    private var sent: PlaybackService.State? = null
    private var sentAt = 0L

    /** Whether to carry on playing when the app goes to the background. */
    val keepsPlaying get() = sent != null

    private val job = scope.launch { snapshotFlow(::state).collect(::sync) }

    init {
        PlaybackService.onAction = ::handle
    }

    private fun state(): PlaybackService.State? {
        if (!Prefs.bool(Prefs.BACKGROUND_PLAYBACK) || c.item == null || c.pausedBySleepTimer || c.errorMessage != null) return null
        return PlaybackService.State(
            title = c.title.ifEmpty { "Pillowcast" },
            subtitle = c.subtitle,
            playing = c.isPlaying,
            // Between episodes nothing plays, but the phone has to stay awake to start the next one.
            busy = c.isPlaying || c.isBuffering || c.upNextSecondsLeft != null,
            positionMs = (c.currentTime * 1000).toLong(),
            durationMs = (c.duration * 1000).toLong(),
            // Only a countdown can be given more minutes; "when this video ends" can't.
            timerActive = c.sleepTimer.mode == SleepMode.COUNTDOWN,
        )
    }

    private fun sync(new: PlaybackService.State?) {
        shake.listen(c.sleepTimer.mode == SleepMode.COUNTDOWN && c.isPlaying && Prefs.bool(Prefs.SHAKE_TO_SNOOZE))
        val old = sent
        if (new == null) {
            sent = null
            if (old != null) PlaybackService.stop(context)
            return
        }
        // Android moves the lock screen's position along by itself; only a jump needs sending.
        val expected = old?.let { it.positionMs + if (it.playing) clock() - sentAt else 0 }
        if (expected != null && new.copy(positionMs = 0) == old.copy(positionMs = 0) && abs(new.positionMs - expected) < 3000) return
        sentAt = clock()
        sent = new.takeIf { PlaybackService.update(context, it) }
    }

    /** A lock screen or notification button, or a shake. All of them mean you're awake. */
    private fun handle(action: String) {
        c.noteActivity()
        when (action) {
            "play" -> c.play()
            "pause" -> c.pause()
            "back" -> c.skip(-10)
            "forward" -> c.skip(30)
            "snooze", "shake" -> c.snooze()
            else -> action.removePrefix("seek:").toLongOrNull()?.let { c.seek(it / 1000.0) }
        }
    }

    fun stop() {
        job.cancel()
        shake.listen(false)
        PlaybackService.onAction = null
        PlaybackService.stop(context)
    }
}
