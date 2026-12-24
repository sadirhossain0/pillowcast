package app.pillowcast.pillowcast.core

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlin.math.ceil
import kotlin.math.max

enum class SleepMode { OFF, COUNTDOWN, END_OF_ITEM }

/** Counts down only while the video plays. The last [fadeDuration] fades the sound; then [onFire]. */
class SleepTimer {
    companion object {
        val presets = listOf(15, 30, 45, 60, 90, 120)

        /** What "snooze" adds: the +15 button, a shake, and the card after the timer paused playback. */
        const val SNOOZE = 15
        val fadeChoices = listOf(1, 3, 5, 10)

        /** Seconds before the end that the sound fades. */
        val fadeDuration get() = max(1, Prefs.int(Prefs.SLEEP_FADE_MINUTES)) * 60.0
    }

    var mode by mutableStateOf(SleepMode.OFF)
        private set
    var remaining by mutableDoubleStateOf(0.0)
        private set
    var chosenMinutes by mutableStateOf<Int?>(null)
        private set

    /** "After N more episodes": how many still play after the current video. */
    var itemsLeft by mutableIntStateOf(0)
        private set

    var onTick: (Double) -> Unit = {}
    var onFire: () -> Unit = {}

    /** A countdown or "stop after" was just set. */
    var onStart: () -> Unit = {}

    val isActive get() = mode != SleepMode.OFF
    val fadesOut get() = Prefs.bool(Prefs.SLEEP_FADE)
    val isFading get() = mode == SleepMode.COUNTDOWN && remaining <= fadeDuration

    val shortLabel
        get() = when (mode) {
            SleepMode.OFF -> ""
            SleepMode.END_OF_ITEM -> if (itemsLeft == 0) "End" else "+$itemsLeft"
            SleepMode.COUNTDOWN -> formatTime(ceil(remaining))
        }

    val endOfItemLabel get() = if (itemsLeft == 0) "Sleeping after this video" else "Stopping after ${plural(itemsLeft, "more episode")}"

    fun start(minutes: Int) {
        mode = SleepMode.COUNTDOWN
        chosenMinutes = minutes
        itemsLeft = 0
        remaining = minutes * 60.0
        onTick(remaining)
        onStart()
    }

    fun startEndOfItem(more: Int = 0) {
        clear(SleepMode.END_OF_ITEM)
        itemsLeft = max(0, more)
        onStart()
    }

    fun extend(minutes: Int) {
        if (mode != SleepMode.COUNTDOWN) return start(minutes)
        remaining += minutes * 60
        onTick(remaining)
    }

    fun cancel() = clear(SleepMode.OFF)

    private fun clear(to: SleepMode) {
        mode = to
        chosenMinutes = null
        itemsLeft = 0
        remaining = 0.0
        onTick(Double.POSITIVE_INFINITY)
    }

    /** A video ended. True when playback should stop here rather than go on to the next one. */
    fun itemEnded(): Boolean {
        if (mode != SleepMode.END_OF_ITEM) return false
        if (itemsLeft > 0) {
            itemsLeft--
            return false
        }
        cancel()
        return true
    }

    /** One step of the countdown, while a video plays. */
    fun advance(seconds: Double) {
        if (mode != SleepMode.COUNTDOWN) return
        remaining = max(0.0, remaining - seconds)
        onTick(remaining)
        if (remaining <= 0) {
            mode = SleepMode.OFF
            chosenMinutes = null
            onFire()
        }
    }
}
