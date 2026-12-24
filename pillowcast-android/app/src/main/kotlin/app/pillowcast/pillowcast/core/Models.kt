package app.pillowcast.pillowcast.core

import org.json.JSONArray
import org.json.JSONObject
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.roundToInt

// Plex data, as the server and plex.tv send it (JSON). Numbers and booleans can arrive as text.

internal fun JSONObject.str(key: String): String? = if (isNull(key)) null else opt(key)?.toString()

internal fun JSONObject.int(key: String): Int? = when (val v = opt(key)) {
    is Boolean -> if (v) 1 else 0
    is Number -> v.toDouble().roundToInt()
    is String -> v.toIntOrNull()
    else -> null
}

internal fun JSONObject.long(key: String): Long? = when (val v = opt(key)) {
    is Number -> v.toLong()
    is String -> v.toLongOrNull()
    else -> null
}

internal fun JSONObject.double(key: String): Double? = when (val v = opt(key)) {
    is Number -> v.toDouble()
    is String -> v.toDoubleOrNull()
    else -> null
}

internal fun JSONObject.bool(key: String): Boolean = when (val v = opt(key)) {
    is Boolean -> v
    is Number -> v.toInt() != 0
    is String -> v == "1" || v.equals("true", ignoreCase = true)
    else -> false
}

internal fun JSONArray.objects(): List<JSONObject> = (0 until length()).mapNotNull { optJSONObject(it) }

internal fun JSONObject.list(key: String): List<JSONObject> = when (val v = opt(key)) {
    is JSONArray -> v.objects()
    is JSONObject -> listOf(v)
    else -> emptyList()
}

data class PlexPin(val id: Long, val code: String, val authToken: String?) {
    constructor(j: JSONObject) : this(j.long("id") ?: 0, j.str("code").orEmpty(), j.str("authToken"))
}

data class PlexUser(val username: String?, val title: String?, val thumb: String?) {
    constructor(j: JSONObject) : this(j.str("username"), j.str("title"), j.str("thumb"))

    val displayName get() = title ?: username ?: "Plex user"
}

/** A profile in the account's Plex Home. */
data class PlexHomeUser(
    val id: Long,
    val uuid: String,
    val title: String,
    val thumb: String?,
    val isAdmin: Boolean,
    val isProtected: Boolean,
) {
    constructor(j: JSONObject) : this(
        id = j.long("id") ?: 0,
        uuid = j.str("uuid").orEmpty(),
        title = j.str("title") ?: j.str("friendlyName") ?: j.str("username") ?: "Profile",
        thumb = j.str("thumb"),
        isAdmin = j.bool("admin"),
        isProtected = j.bool("protected"),
    )
}

data class PlexConnection(val uri: String, val protocol: String, val local: Boolean, val relay: Boolean, val ipv6: Boolean) {
    constructor(j: JSONObject) : this(j.str("uri").orEmpty(), j.str("protocol").orEmpty(), j.bool("local"), j.bool("relay"), j.bool("IPv6"))

    /** Lower is better: local HTTPS, local HTTP, remote, then Plex's slow relay. */
    val rank
        get() = when {
            relay -> 3
            local -> if (protocol == "https") 0 else 1
            else -> 2
        }
}

data class PlexResource(
    val name: String,
    val provides: String,
    val clientIdentifier: String,
    val accessToken: String?,
    val owned: Boolean,
    val connections: List<PlexConnection>,
) {
    constructor(j: JSONObject) : this(
        name = j.str("name") ?: "Plex Server",
        provides = j.str("provides").orEmpty(),
        clientIdentifier = j.str("clientIdentifier").orEmpty(),
        accessToken = j.str("accessToken"),
        owned = j.bool("owned"),
        connections = j.list("connections").map(::PlexConnection),
    )

    val isServer get() = "server" in provides.split(",")
}

data class PlexLibrary(val key: String, val title: String, val type: String, val serverID: String) {
    constructor(j: JSONObject, serverID: String) : this(j.str("key").orEmpty(), j.str("title") ?: "Library", j.str("type").orEmpty(), serverID)

    val id get() = "$serverID/$key"
    val isVideo get() = type == "movie" || type == "show"
}

data class PlexStream(
    val id: Int,
    val streamType: Int,
    val codec: String?,
    val label: String,
    val language: String?,
    val languageCode: String?,
    val key: String?,
    val selected: Boolean,
    val isDefault: Boolean,
    val forced: Boolean,
) {
    constructor(j: JSONObject) : this(
        id = j.int("id") ?: 0,
        streamType = j.int("streamType") ?: 0,
        codec = j.str("codec"),
        label = j.str("extendedDisplayTitle") ?: j.str("displayTitle") ?: j.str("title") ?: j.str("language") ?: "Track ${j.int("id") ?: 0}",
        language = j.str("language"),
        languageCode = j.str("languageCode"),
        key = j.str("key"),
        selected = j.bool("selected"),
        isDefault = j.bool("default"),
        forced = j.bool("forced"),
    )

    val isAudio get() = streamType == 2
    val isSubtitle get() = streamType == 3

    /** A subtitle file next to the video, rather than inside it. */
    val isExternal get() = !key.isNullOrEmpty()
}

data class PlexPart(
    val id: Int,
    val key: String?,
    /** Where the file is on the server. Only the server's owner is told. */
    val file: String?,
    val container: String?,
    val indexes: String?,
    val streams: List<PlexStream>,
) {
    constructor(j: JSONObject) : this(
        id = j.int("id") ?: 0,
        key = j.str("key"),
        file = j.str("file"),
        container = j.str("container"),
        indexes = j.str("indexes"),
        streams = j.list("Stream").map(::PlexStream),
    )

    val hasPreviewThumbnails get() = indexes?.contains("sd") ?: false
    val audioStreams get() = streams.filter { it.isAudio }
    val subtitleStreams get() = streams.filter { it.isSubtitle }
}

data class PlexMedia(val duration: Long?, val videoCodec: String?, val videoResolution: String?, val parts: List<PlexPart>) {
    constructor(j: JSONObject) : this(j.long("duration"), j.str("videoCodec"), j.str("videoResolution"), j.list("Part").map(::PlexPart))
}

/** Where Plex detected an intro or the credits (needs Plex Pass on the server). Times in seconds. */
data class PlexMarker(val id: Int, val type: String, val start: Double, val end: Double, val isFinal: Boolean) {
    constructor(j: JSONObject) : this(
        id = j.int("id") ?: (j.int("startTimeOffset") ?: 0),
        type = j.str("type").orEmpty(),
        start = (j.int("startTimeOffset") ?: 0) / 1000.0,
        end = (j.int("endTimeOffset") ?: 0) / 1000.0,
        isFinal = j.bool("final"),
    )

    val isIntro get() = type == "intro"
    val isCredits get() = type == "credits"
}

/** An actor and the character they play. */
data class PlexRole(val tagID: Int?, val name: String, val character: String?, val thumb: String?) {
    constructor(j: JSONObject) : this(j.int("id"), j.str("tag").orEmpty(), j.str("role"), j.str("thumb"))
}

/** One movie, show, season, episode, collection, playlist or extra ("Metadata" in Plex's API). */
data class PlexItem(
    val ratingKey: String,
    val key: String = "",
    val type: String,
    val title: String,
    /** The server this item lives on (its machine identifier). */
    val serverID: String = "",
    val summary: String? = null,
    val thumb: String? = null,
    val art: String? = null,
    val parentThumb: String? = null,
    val grandparentThumb: String? = null,
    val grandparentArt: String? = null,
    val parentTitle: String? = null,
    val grandparentTitle: String? = null,
    val grandparentRatingKey: String? = null,
    val contentRating: String? = null,
    val subtype: String? = null,
    val composite: String? = null,
    val tagline: String? = null,
    val studio: String? = null,
    val year: Int? = null,
    val index: Int? = null,
    val parentIndex: Int? = null,
    /** Milliseconds. */
    val duration: Long? = null,
    val viewOffset: Long? = null,
    val viewCount: Int? = null,
    val leafCount: Int? = null,
    val viewedLeafCount: Int? = null,
    val childCount: Int? = null,
    val extraType: Int? = null,
    val lastViewedAt: Long? = null,
    val librarySectionID: Int? = null,
    val audienceRating: Double? = null,
    val genres: List<String> = emptyList(),
    val directors: List<String> = emptyList(),
    val writers: List<String> = emptyList(),
    val roles: List<PlexRole> = emptyList(),
    val media: List<PlexMedia> = emptyList(),
    val markers: List<PlexMarker> = emptyList(),
) {
    companion object {
        fun from(j: JSONObject, serverID: String = ""): PlexItem {
            fun tags(key: String) = j.list(key).mapNotNull { it.str("tag") }.filter { it.isNotEmpty() }
            return PlexItem(
                ratingKey = j.str("ratingKey").orEmpty(),
                key = j.str("key").orEmpty(),
                type = j.str("type").orEmpty(),
                title = j.str("title").orEmpty(),
                serverID = serverID,
                summary = j.str("summary"),
                thumb = j.str("thumb"),
                art = j.str("art"),
                parentThumb = j.str("parentThumb"),
                grandparentThumb = j.str("grandparentThumb"),
                grandparentArt = j.str("grandparentArt"),
                parentTitle = j.str("parentTitle"),
                grandparentTitle = j.str("grandparentTitle"),
                grandparentRatingKey = j.str("grandparentRatingKey"),
                contentRating = j.str("contentRating"),
                subtype = j.str("subtype"),
                composite = j.str("composite"),
                tagline = j.str("tagline"),
                studio = j.str("studio"),
                year = j.int("year"),
                index = j.int("index"),
                parentIndex = j.int("parentIndex"),
                duration = j.long("duration"),
                viewOffset = j.long("viewOffset"),
                viewCount = j.int("viewCount"),
                leafCount = j.int("leafCount"),
                viewedLeafCount = j.int("viewedLeafCount"),
                childCount = j.int("childCount"),
                extraType = j.int("extraType"),
                lastViewedAt = j.long("lastViewedAt"),
                librarySectionID = j.int("librarySectionID"),
                audienceRating = j.double("audienceRating"),
                genres = tags("Genre"),
                directors = tags("Director"),
                writers = tags("Writer"),
                roles = j.list("Role").map(::PlexRole).filter { it.name.isNotEmpty() },
                media = j.list("Media").map(::PlexMedia),
                markers = j.list("Marker").map(::PlexMarker).filter { (it.isIntro || it.isCredits) && it.end > it.start }.sortedBy { it.start },
            )
        }
    }

    /** Unique across servers: two servers can use the same ratingKey. */
    val id get() = "$serverID/$ratingKey"

    val isPlayable get() = type == "movie" || type == "episode" || type == "clip"
    val isContainer get() = type == "show" || type == "season"
    val isCollection get() = type == "collection"
    val isPlaylist get() = type == "playlist"
    val isTrailer get() = subtype == "trailer" || extraType == 1
    val part get() = media.firstOrNull()?.parts?.firstOrNull()

    val isWatched
        get() = if (isContainer) (leafCount ?: 0) > 0 && viewedLeafCount == leafCount else (viewCount ?: 0) > 0

    val unwatchedCount: Int?
        get() = if (!isContainer || leafCount == null) null else (leafCount - (viewedLeafCount ?: 0)).takeIf { it > 0 }

    /** Fraction watched, for items that were started but not finished. */
    val progress: Float?
        get() {
            val offset = viewOffset ?: return null
            val total = duration ?: return null
            return if (offset <= 0 || total <= 0) null else (offset.toFloat() / total).coerceIn(0f, 1f)
        }

    val episodeCode get() = if (type == "episode") "S${parentIndex ?: 0} · E${index ?: 0}" else null

    val posterPath
        get() = when (type) {
            "episode" -> grandparentThumb ?: parentThumb ?: thumb
            "season" -> thumb ?: parentThumb
            "playlist" -> composite ?: thumb
            else -> thumb
        }

    val landscapePath get() = if (type == "episode") thumb ?: art ?: grandparentArt else art ?: thumb
    val backdropPath get() = art ?: grandparentArt

    val cardTitle
        get() = when (type) {
            "episode" -> grandparentTitle ?: title
            "season" -> parentTitle ?: title
            else -> title
        }

    val cardSubtitle: String
        get() = when (type) {
            "episode" -> listOfNotNull(episodeCode, title).joinToString(" — ")
            "season" -> title
            "show" -> leafCount?.let { plural(it, "episode") } ?: year?.toString().orEmpty()
            "collection" -> childCount?.let { plural(it, "item") }.orEmpty()
            "playlist" -> leafCount?.let { plural(it, "item") }.orEmpty()
            "clip" -> extraLabel
            else -> year?.toString().orEmpty()
        }

    val extraLabel: String
        get() = when (subtype) {
            "trailer" -> "Trailer"
            "behindTheScenes" -> "Behind the Scenes"
            "deletedScene" -> "Deleted Scene"
            "featurette" -> "Featurette"
            "interview" -> "Interview"
            "sceneOrSample", "scene" -> "Scene"
            "short" -> "Short"
            else -> when (extraType) {
                1 -> "Trailer"
                2 -> "Deleted Scene"
                3 -> "Interview"
                5 -> "Behind the Scenes"
                6 -> "Scene"
                9 -> "Featurette"
                10 -> "Short"
                else -> "Extra"
            }
        }

    val durationText get() = duration?.let(::formatDuration)

    val remainingText: String?
        get() {
            val offset = viewOffset ?: return null
            val total = duration ?: return null
            return if (offset <= 0 || total <= offset) null else "${formatDuration(total - offset)} left"
        }
}

data class PlexHub(val title: String, val identifier: String, val items: List<PlexItem>, val serverID: String, val serverName: String) {
    /** Current servers call it "home.continue"; older ones "home.ondeck" or "…continueWatching". */
    val isContinueWatching: Boolean
        get() {
            val id = identifier.lowercase()
            return id.endsWith(".continue") || "continuewatching" in id || "ondeck" in id || "inprogress" in id
        }

    val isRecent get() = "recent" in identifier.lowercase()
}

fun plural(n: Int, word: String) = "$n $word${if (n == 1) "" else "s"}"

/** "1:02:03" or "2:03". */
fun formatTime(seconds: Double): String {
    val total = if (seconds.isFinite() && seconds > 0) floor(seconds).toLong() else 0
    val h = total / 3600
    val m = total % 3600 / 60
    val s = total % 60
    return if (h > 0) "%d:%02d:%02d".format(h, m, s) else "%d:%02d".format(m, s)
}

/** "1 hr 5 min", "42 min". */
fun formatDuration(ms: Long): String = minutesText(max(1, (ms / 60000.0).roundToInt()))

fun minutesText(minutes: Int): String = when {
    minutes < 60 -> "$minutes min"
    minutes % 60 == 0 -> "${minutes / 60} hr"
    else -> "${minutes / 60} hr ${minutes % 60} min"
}
