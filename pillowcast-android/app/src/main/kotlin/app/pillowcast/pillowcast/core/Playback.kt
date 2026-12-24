package app.pillowcast.pillowcast.core

import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

// The player's rules that don't need a player, so they can be tested on their own. Times in milliseconds.

/**
 * When to try again after losing a stream, and when to give up. After waking from sleep the network can take a
 * while to come back, so one try isn't enough.
 */
class Recovery {
    companion object {
        const val LIMIT = 3 * 60_000L
        private val delays = longArrayOf(0, 2000, 4000, 8000, 15000)
    }

    private var ends: Long? = null
    private var recoveredAt: Long? = null
    private var attempts = 0
    private var opened = 0

    val isActive get() = ends != null

    /** How long to wait before the next try, or null once it has gone on for too long. */
    fun next(now: Long): Long? {
        val ends = ends
        if (ends == null) {
            // Lost again right after coming back: carry on counting, so it isn't opened over and over.
            if (recoveredAt?.let { now - it > 30_000 } != false) {
                attempts = 0
                opened = 0
            }
            this.ends = now + LIMIT
        } else if (now > ends) {
            stop()
            return null
        }
        return delays[min(attempts++, delays.size - 1)]
    }

    /**
     * Call when opening the stream again. True once the server has answered several times and it still doesn't play,
     * so it's the file. Tries while the server was away say nothing about that.
     */
    fun openedInVain() = ++opened > 3

    fun recovered(now: Long) {
        ends = null
        recoveredAt = now
    }

    fun stop() {
        ends = null
        recoveredAt = null
        attempts = 0
        opened = 0
    }
}

/**
 * A dropped connection can look like the end of the video. Real ends come near the end; [lastEarlyEnd] is where the
 * stream last stopped early, as a file that stops twice in the same place really is that short. In seconds.
 */
fun endedEarly(position: Double, duration: Double, lastEarlyEnd: Double? = null): Boolean {
    if (duration <= 0 || duration - position <= max(15.0, duration * 0.02)) return false
    return lastEarlyEnd == null || abs(position - lastEarlyEnd) >= 5
}

/** Notices when a stream that should be playing has stopped arriving. */
class StallWatch {
    private var since: Long? = null

    fun reset() {
        since = null
    }

    /** True once [stalled] has held for 20 seconds; then it starts counting again. */
    fun update(stalled: Boolean, now: Long): Boolean {
        if (!stalled) {
            since = null
            return false
        }
        val start = since ?: now.also { since = it }
        if (now - start < 20_000) return false
        since = null
        return true
    }
}

enum class AutoSkip { NONE, SKIP, TO_MARKER_END }

/**
 * What to do on reaching an intro or credits by itself. Skipping credits can start the next episode, but only when it
 * would have started anyway (autoplay, the Sleep Mix, or "after N episodes"); otherwise it skips to the end of the
 * credits and stops there.
 */
fun autoSkipAction(marker: PlexMarker, skipIntros: Boolean, skipCredits: Boolean, skipGoesToNext: Boolean, nextWouldPlay: Boolean) = when {
    marker.isIntro -> if (skipIntros) AutoSkip.SKIP else AutoSkip.NONE
    !marker.isCredits || !skipCredits -> AutoSkip.NONE
    skipGoesToNext && !nextWouldPlay -> AutoSkip.TO_MARKER_END
    else -> AutoSkip.SKIP
}

/**
 * Timeline preview thumbnails from the server's BIF file: a small JPEG every few seconds. Roku's format: a 64-byte
 * header, then (timestamp, offset) pairs, then the JPEGs.
 */
class PreviewThumbnails private constructor(private val data: ByteArray, private val frames: List<Frame>) {
    private class Frame(val time: Double, val start: Int, val end: Int)

    val count get() = frames.size

    /** Which picture is shown at [seconds] into the video. */
    fun indexAt(seconds: Double) = max(0, frames.indexOfLast { it.time <= seconds })
    fun jpeg(index: Int) = data.copyOfRange(frames[index].start, frames[index].end)

    companion object {
        private val magic = byteArrayOf(0x89.toByte(), 0x42, 0x49, 0x46, 0x0D, 0x0A, 0x1A, 0x0A)

        fun parse(data: ByteArray): PreviewThumbnails? {
            if (data.size <= 72 || !data.copyOf(8).contentEquals(magic)) return null
            val words = ByteBuffer.wrap(data).order(ByteOrder.LITTLE_ENDIAN)
            val interval = words.getInt(16).let { if (it == 0) 1000 else it }
            val frames = mutableListOf<Frame>()
            for (i in 0 until words.getInt(12)) {
                val entry = 64 + i * 8
                if (entry + 16 > data.size) break
                val start = words.getInt(entry + 4)
                val end = words.getInt(entry + 12)
                if (start !in 0..<end || end > data.size) break
                frames += Frame(words.getInt(entry).toDouble() * interval / 1000, start, end)
            }
            return if (frames.isEmpty()) null else PreviewThumbnails(data, frames)
        }
    }
}
