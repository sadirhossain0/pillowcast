package app.pillowcast.pillowcast.core

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import org.json.JSONArray
import org.json.JSONObject
import java.time.Instant
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.format.DateTimeParseException
import java.time.format.TextStyle
import java.util.Locale
import kotlin.math.roundToInt

/** "Still watching?": after this long with no input, ask quietly, then fade out and pause. */
object StillWatching {
    val choices = listOf(0, 30, 45, 60, 90, 120)

    /** How many seconds the question waits for an answer before pausing. */
    const val GRACE = 60.0
    val minutes get() = Prefs.int(Prefs.STILL_WATCHING)
    fun title(minutes: Int) = if (minutes == 0) "Never" else "After ${minutesText(minutes)}"
}

/** What happens to episodes that played on while you were probably asleep. */
enum class SleptThroughMode(val key: String, val title: String) {
    ASK("ask", "Ask me afterwards"),
    KEEP_UNWATCHED("keepUnwatched", "Keep them unwatched"),
    COUNT("countAsWatched", "Count them as watched");

    companion object {
        val current get() = entries.firstOrNull { it.key == Prefs.string(Prefs.SLEPT_THROUGH) } ?: ASK
    }
}

/** A video as the sleep journal remembers it. */
data class JournalItem(
    val serverID: String,
    val ratingKey: String,
    val title: String,
    val showKey: String? = null,
    val season: Int? = null,
    val episode: Int? = null,
    /** It had been watched before tonight: a rewatch stays watched. */
    val wasWatched: Boolean = false,
) {
    constructor(item: PlexItem) : this(
        serverID = item.serverID,
        ratingKey = item.ratingKey,
        title = item.cardTitle,
        showKey = item.grandparentRatingKey,
        season = item.parentIndex.takeIf { item.type == "episode" },
        episode = item.index.takeIf { item.type == "episode" },
        wasWatched = item.isWatched,
    )

    constructor(j: JSONObject) : this(
        j.str("serverID").orEmpty(), j.str("ratingKey").orEmpty(), j.str("title").orEmpty(),
        j.str("showKey"), j.int("season"), j.int("episode"), j.bool("wasWatched"),
    )

    val id get() = "$serverID/$ratingKey"
    val code get() = episode?.let { if (season != null) "S$season E$it" else "E$it" }

    fun json(): JSONObject = JSONObject().put("serverID", serverID).put("ratingKey", ratingKey).put("title", title)
        .putOpt("showKey", showKey).putOpt("season", season).putOpt("episode", episode).put("wasWatched", wasWatched)
}

/** The Flutter app wrote dates as local text. */
private fun oldDate(text: String): Long? = try {
    LocalDateTime.parse(text.removeSuffix("Z")).atZone(ZoneId.systemDefault()).toInstant().toEpochMilli()
} catch (_: DateTimeParseException) {
    null
}

/** One night: where you were last awake, and what played after that. */
data class DozeRecord(
    val date: Long,
    val item: JournalItem,
    /** Seconds into [item] when you last touched the device. */
    val position: Double,
    /** [item] played on to its end after you dozed off. */
    val itemFinished: Boolean = false,
    val sleptThrough: List<JournalItem> = emptyList(),
    val answered: Boolean = false,
    val bannerDismissed: Boolean = false,
    val id: String = "$date",
) {
    constructor(j: JSONObject) : this(
        date = j.long("date") ?: j.str("date")?.let(::oldDate) ?: System.currentTimeMillis(),
        item = JournalItem(j.getJSONObject("item")),
        position = j.double("position") ?: 0.0,
        itemFinished = j.bool("itemFinished"),
        sleptThrough = j.list("sleptThrough").map(::JournalItem),
        answered = j.bool("answered"),
        bannerDismissed = j.bool("bannerDismissed"),
        id = j.str("id").orEmpty(),
    )

    fun json(): JSONObject = JSONObject().put("id", id).put("date", date).put("item", item.json()).put("position", position)
        .put("itemFinished", itemFinished).put("sleptThrough", JSONArray(sleptThrough.map { it.json() }))
        .put("answered", answered).put("bannerDismissed", bannerDismissed)

    val needsAnswer get() = sleptThrough.isNotEmpty() && !answered && SleptThroughMode.current != SleptThroughMode.COUNT

    /** "episodes 4–6", "episode 4", or "the next 2 videos". */
    val sleptSummary: String
        get() {
            val numbers = sleptThrough.mapNotNull { it.episode }
            val oneSeason = sleptThrough.distinctBy { it.title to it.season }.size == 1
            if (oneSeason && numbers.size == sleptThrough.size) {
                if (numbers.size == 1) return "episode ${numbers[0]}"
                val consecutive = numbers.withIndex().all { (i, n) -> n == numbers[0] + i }
                return if (consecutive) "episodes ${numbers.first()}–${numbers.last()}" else "episodes ${numbers.joinToString(", ")}"
            }
            return if (sleptThrough.size == 1) "the next video" else "the next ${sleptThrough.size} videos"
        }

    /** "last night", "earlier tonight", "yesterday", "on Tuesday". */
    fun whenText(now: Long = System.currentTimeMillis()): String {
        val then = Instant.ofEpochMilli(date).atZone(ZoneId.systemDefault())
        val today = Instant.ofEpochMilli(now).atZone(ZoneId.systemDefault()).toLocalDate()
        return when (then.toLocalDate()) {
            today -> if (then.hour < 6) "last night" else if (then.hour >= 18) "earlier tonight" else "earlier today"
            today.minusDays(1) -> if (then.hour >= 18) "last night" else "yesterday"
            else -> "on ${then.dayOfWeek.getDisplayName(TextStyle.FULL, Locale.ENGLISH)}"
        }
    }
}

private fun savedList(key: String): List<JSONObject> = runCatching { JSONArray(Prefs.string(key)).objects() }.getOrDefault(emptyList())
private fun saveList(key: String, items: List<JSONObject>) = Prefs.set(key, JSONArray(items).toString())

/** Remembers the nights you dozed off, so Pillowcast can offer to pick up from there. */
object SleepJournal {
    private const val KEY = "sleepJournal"
    private const val DAY = 24 * 3600_000L
    var records by mutableStateOf(emptyList<DozeRecord>())
        private set

    fun load() {
        val now = System.currentTimeMillis()
        records = savedList(KEY).mapNotNull { runCatching { DozeRecord(it) }.getOrNull() }.filter { now - it.date < 14 * DAY }
    }

    /** The latest night, for the home screen, until it's dismissed or three days old. */
    val bannerRecord get() = records.firstOrNull()?.takeIf { !it.bannerDismissed && System.currentTimeMillis() - it.date < 3 * DAY }

    /** A doze in this video or, for a show, in one of its episodes. */
    fun recordFor(item: PlexItem) = records.firstOrNull {
        it.item.serverID == item.serverID && (it.item.ratingKey == item.ratingKey || item.type == "show" && it.item.showKey == item.ratingKey)
    }

    fun add(record: DozeRecord) = save((listOf(record) + records.filter { it.item.id != record.item.id }).take(12))
    fun update(id: String, change: (DozeRecord) -> DozeRecord) = save(records.map { if (it.id == id) change(it) else it })
    fun remove(id: String) = save(records.filter { it.id != id })

    private fun save(new: List<DozeRecord>) {
        records = new
        saveList(KEY, new.map { it.json() })
    }

    /**
     * Undoes what playing on while you slept did to your watch history: videos you hadn't seen before
     * go back to unwatched, and the one you dozed off in resumes where you were last awake.
     */
    suspend fun keepUnwatched(record: DozeRecord, server: (String) -> PlexServer?) {
        for (slept in record.sleptThrough) if (!slept.wasWatched) runCatching { server(slept.serverID)?.setWatched(slept.ratingKey, false) }
        server(record.item.serverID)?.let {
            runCatching {
                if (record.itemFinished && !record.item.wasWatched) it.setWatched(record.item.ratingKey, false)
                it.setProgress(record.item.ratingKey, record.position)
            }
        }
        update(record.id) { it.copy(answered = true) }
    }
}

/**
 * How long it takes you to fall asleep: from starting to watch (or setting a sleep timer) to the last time you
 * touched the device, on nights the sleep timer ended with nobody around. Kept on this device only.
 */
object SleepStats {
    data class Night(val date: Long, val minutes: Double)

    private const val KEY = "sleepStats"

    /** Nights needed before saying anything. */
    const val ENOUGH = 5

    /** Newest first. */
    var nights by mutableStateOf(emptyList<Night>())
        private set

    fun load() {
        nights = savedList(KEY).mapNotNull { Night(it.long("d") ?: return@mapNotNull null, it.double("m") ?: return@mapNotNull null) }
    }

    /** One a night: falling asleep again within 10 hours replaces the earlier one. */
    fun note(start: Long, lastActive: Long) {
        val minutes = (lastActive - start) / 60_000.0
        if (minutes < 1 || minutes > 6 * 60) return
        val earlier = if (nights.isNotEmpty() && lastActive - nights[0].date < 10 * 3600_000L) nights.drop(1) else nights
        save((listOf(Night(lastActive, minutes)) + earlier).take(60))
    }

    fun clear() = save(emptyList())

    private fun save(new: List<Night>) {
        nights = new
        saveList(KEY, new.map { JSONObject().put("d", it.date).put("m", it.minutes) })
    }

    private val recent get() = nights.take(30).map { it.minutes }

    /** The middle of your last 30 nights, in whole minutes; null until there are [ENOUGH]. */
    val typicalMinutes get() = typical(recent)
    val suggestedTimer get() = suggest(recent)

    fun typical(minutes: List<Double>): Int? {
        if (minutes.size < ENOUGH) return null
        val sorted = minutes.sorted()
        val mid = sorted.size / 2
        return (if (sorted.size % 2 == 1) sorted[mid] else (sorted[mid - 1] + sorted[mid]) / 2).roundToInt()
    }

    /** The shortest timer choice that runs at least 10 minutes past when you'd fallen asleep on four nights in five. */
    fun suggest(minutes: List<Double>, choices: List<Int> = SleepTimer.presets): Int? {
        if (minutes.size < ENOUGH) return null
        val p80 = minutes.sorted()[((minutes.size - 1) * 0.8).roundToInt()]
        return choices.firstOrNull { it >= p80 + 10 } ?: choices.last()
    }

    /** "You usually drift off about 24 minutes in." */
    val sentence get() = typicalMinutes?.takeIf { it >= 1 }?.let { "You usually drift off about ${if (it < 60) "$it minutes" else minutesText(it)} in." }
}

data class MixShow(val serverID: String, val ratingKey: String, val title: String, val thumb: String?) {
    constructor(j: JSONObject) : this(j.str("serverID").orEmpty(), j.str("ratingKey").orEmpty(), j.str("title").orEmpty(), j.str("thumb"))
    constructor(item: PlexItem) : this(item.serverID, item.ratingKey, item.title, item.thumb)

    val id get() = "$serverID/$ratingKey"
    fun json(): JSONObject = JSONObject().put("serverID", serverID).put("ratingKey", ratingKey).put("title", title).putOpt("thumb", thumb)
}

/** Comfort shows to fall asleep to: random episodes, played privately. */
object SleepMix {
    private const val KEY = "sleepMixShows"
    private const val BLOCKED = "sleepMixBlocked"
    var shows by mutableStateOf(emptyList<MixShow>())
        private set

    /** Episodes (by id) the mix never plays. */
    var blocked by mutableStateOf(emptySet<String>())
        private set

    fun load() {
        shows = savedList(KEY).map(::MixShow)
        blocked = runCatching { JSONArray(Prefs.string(BLOCKED)).let { a -> (0 until a.length()).map(a::getString).toSet() } }.getOrDefault(emptySet())
    }

    operator fun contains(item: PlexItem) = shows.any { it.id == item.id }

    fun toggle(item: PlexItem) {
        if (item.type != "show") return
        save(if (item in this) shows.filter { it.id != item.id } else shows + MixShow(item))
    }

    fun remove(show: MixShow) = save(shows.filter { it.id != show.id })

    private fun save(new: List<MixShow>) {
        shows = new
        saveList(KEY, new.map { it.json() })
    }

    fun block(episode: PlexItem) = saveBlocked(blocked + episode.id)
    fun clearBlocked() = saveBlocked(emptySet())
    private fun saveBlocked(ids: Set<String>) {
        blocked = ids
        Prefs.set(BLOCKED, JSONArray(ids).toString())
    }

    /**
     * The episodes of one show the mix may pick from: never a blocked one or the one playing, only watched
     * ones when [watchedOnly] (unless none are), and not a recent pick while others remain.
     */
    fun pool(
        episodes: List<PlexItem>,
        current: String? = null,
        recent: Collection<String> = emptyList(),
        blocked: Set<String> = emptySet(),
        watchedOnly: Boolean = false,
    ): List<PlexItem> {
        var candidates = episodes.filter { it.id != current && it.id !in blocked }
        if (watchedOnly) candidates = candidates.filter { it.isWatched }.ifEmpty { candidates }
        return candidates.filter { it.id !in recent }.ifEmpty { candidates }
    }
}
