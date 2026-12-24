package app.pillowcast.pillowcast.core

import java.net.URI
import java.net.URLDecoder

/** What the player is asked to play. */
data class PlayRequest(
    val ratingKey: String,
    val serverID: String = "",
    val resume: Boolean = true,
    /** Seconds; overrides the saved resume point. */
    val startAt: Double? = null,
    val playlistKey: String? = null,
    val sleepMix: Boolean = false,
    /** Random episodes of this one show, one after another (a one-show Sleep Mix). */
    val shuffleShow: MixShow? = null,
    val isPrivate: Boolean = false,
    val sleep: SleepCommand? = null,
    /** Start with the screen dimmed and the sound playing (Go to Sleep). */
    val startDimmed: Boolean = false,
) {
    constructor(item: PlexItem, isPrivate: Boolean = false) : this(item.ratingKey, item.serverID, isPrivate = isPrivate)

    companion object {
        fun mix(minutes: Int) = PlayRequest("sleep-mix", resume = false, sleepMix = true, isPrivate = true, sleep = timer(minutes))
        fun timer(minutes: Int) = if (minutes > 0) SleepCommand.Minutes(minutes) else null
    }
}

/**
 * Go to Sleep: one tap for bedtime. It plays the Sleep Mix, or else what you were last watching, with the sleep
 * timer from Settings and, if chosen there, the screen dimmed.
 */
class GoToSleep private constructor(val item: PlexItem?, val minutes: Int, val dims: Boolean, private val mixCount: Int) {
    companion object {
        val timerChoices = listOf(0) + SleepTimer.presets

        /** Null when there's nothing to start: an empty Sleep Mix and nothing in Continue Watching. */
        fun plan(continueWatching: List<PlexItem>, mixCount: Int, minutes: Int, dims: Boolean): GoToSleep? {
            if (mixCount > 0) return GoToSleep(null, minutes, dims, mixCount)
            return GoToSleep(continueWatching.firstOrNull { it.isPlayable } ?: return null, minutes, dims, 0)
        }
    }

    val request get() = (item?.let { PlayRequest(it).copy(sleep = PlayRequest.timer(minutes)) } ?: PlayRequest.mix(minutes)).copy(startDimmed = dims)

    /** "Your Sleep Mix (3 shows) · 60-minute sleep timer · screen dimmed" */
    val summary: String
        get() {
            val what = when {
                item == null -> "Your Sleep Mix (${plural(mixCount, "show")})"
                item.type == "episode" && item.grandparentTitle != null -> "${item.grandparentTitle} S${item.parentIndex ?: 0} E${item.index ?: 0}"
                else -> item.title
            }
            return listOfNotNull(what, if (minutes > 0) "$minutes-minute sleep timer" else "no sleep timer", "screen dimmed".takeIf { dims }).joinToString(" · ")
        }
}

/** A sleep timer setting, from the menus or from a link. */
sealed interface SleepCommand {
    data class Minutes(val minutes: Int) : SleepCommand

    /** Stop when this video ends, after this many more episodes. */
    data class AfterEpisodes(val more: Int) : SleepCommand
    data object Off : SleepCommand

    fun apply(timer: SleepTimer) = when (this) {
        is Minutes -> timer.start(minutes)
        is AfterEpisodes -> timer.startEndOfItem(more)
        Off -> timer.cancel()
    }

    val confirmation
        get() = when (this) {
            is Minutes -> "Sleep timer set for ${minutesText(minutes)}"
            is AfterEpisodes -> if (more == 0) "Stopping when this video ends" else "Stopping after ${plural(more, "more episode")}"
            Off -> "Sleep timer off"
        }
}

/**
 * pillowcast:// links, for shortcuts, home-screen widgets, Tasker and the like:
 *
 *     pillowcast://play?show=The%20Office          the next episode of a show
 *     pillowcast://play?title=Arrival&private=1    a movie, without touching watch history
 *     pillowcast://play?show=Friends&sleep=45      …with a 45-minute sleep timer
 *     pillowcast://sleep?minutes=45                sleep timer on what's playing
 *     pillowcast://sleep?episodes=2                finish this episode, play 2 more, then stop
 *     pillowcast://sleep?off                       cancel the sleep timer
 *     pillowcast://pause  ·  resume  ·  toggle
 *     pillowcast://mix?sleep=60                    start the Sleep Mix
 */
sealed interface ShortcutLink {
    data class Play(val query: String, val showsOnly: Boolean, val isPrivate: Boolean, val sleep: SleepCommand?) : ShortcutLink
    data class Sleep(val command: SleepCommand) : ShortcutLink
    data class Mix(val minutes: Int?) : ShortcutLink
    data object Pause : ShortcutLink
    data object Resume : ShortcutLink
    data object Toggle : ShortcutLink

    companion object {
        fun parse(link: String): ShortcutLink? {
            val url = runCatching { URI(link) }.getOrNull() ?: return null
            if (!url.scheme.equals("pillowcast", ignoreCase = true)) return null
            // "pillowcast:pause" has no "//", so everything after the colon is one piece.
            val rest = if (url.isOpaque) url.rawSchemeSpecificPart else "${url.rawAuthority.orEmpty()}${url.rawPath.orEmpty()}?${url.rawQuery.orEmpty()}"
            val query = rest.substringAfter("?", "").split("&").filter { it.isNotEmpty() }.associate {
                decode(it.substringBefore("=")).lowercase() to decode(it.substringAfter("=", ""))
            }
            val sleep = sleepCommand(query)
            return when (rest.substringBefore("?").replace("/", "").lowercase()) {
                "play", "watch" -> {
                    val isPrivate = (query["private"] ?: "no").lowercase() in listOf("", "1", "true", "yes")
                    val show = query["show"]?.ifEmpty { null }
                    val title = (query["title"] ?: query["q"])?.ifEmpty { null }
                    (show ?: title)?.let { Play(it, show != null, isPrivate, sleep) }
                }
                "sleep", "timer" -> sleep?.let(::Sleep)
                "pause" -> Pause
                "resume" -> Resume
                "toggle", "playpause", "play-pause" -> Toggle
                "mix", "sleepmix", "sleep-mix" -> Mix((query["sleep"] ?: query["minutes"])?.toIntOrNull())
                else -> null
            }
        }

        private fun decode(text: String) = runCatching { URLDecoder.decode(text, "UTF-8") }.getOrDefault(text)

        private fun sleepCommand(query: Map<String, String>): SleepCommand? {
            if ("off" in query || "cancel" in query) return SleepCommand.Off
            (query["minutes"] ?: query["sleep"])?.toIntOrNull()?.let {
                return if (it > 0) SleepCommand.Minutes(it.coerceAtMost(1440)) else SleepCommand.Off
            }
            query["episodes"]?.toIntOrNull()?.let { return SleepCommand.AfterEpisodes(it.coerceIn(0, 20)) }
            return if ("end" in query) SleepCommand.AfterEpisodes(0) else null
        }
    }
}
