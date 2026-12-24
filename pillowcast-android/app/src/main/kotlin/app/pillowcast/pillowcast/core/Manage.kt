package app.pillowcast.pillowcast.core

import org.json.JSONObject

// Looking after a server you own, as Plex's own app does: its settings, who's watching, and renaming,
// refreshing or deleting what's in its libraries.

/** One of a Plex Media Server's own settings. */
data class PlexSetting(
    val id: String,
    val label: String,
    val summary: String,
    /** "bool", "int", "double" or "text". */
    val type: String,
    val group: String,
    val hidden: Boolean,
    val advanced: Boolean,
    val value: String,
    /** The choices, as (value, title). */
    val options: List<Pair<String, String>>,
) {
    constructor(j: JSONObject) : this(
        id = j.str("id").orEmpty(),
        label = j.str("label").orEmpty(),
        summary = j.str("summary").orEmpty(),
        type = j.str("type") ?: "text",
        group = j.str("group").orEmpty(),
        hidden = j.bool("hidden"),
        advanced = j.bool("advanced"),
        value = j.str("value").orEmpty(),
        options = parseOptions(j.str("enumValues").orEmpty()),
    )

    val title get() = label.ifEmpty { id }
    val isOn get() = value == "1" || value.equals("true", ignoreCase = true)

    val groupTitle
        get() = when (group) {
            "" -> "Other"
            "butler" -> "Scheduled Tasks"
            "dlna" -> "DLNA"
            else -> group.replaceFirstChar { it.uppercase() }
        }

    /** Whether the text typed for a number setting is a number. */
    fun accepts(text: String) = when (type) {
        "int" -> text.toLongOrNull() != null
        "double" -> text.toDoubleOrNull() != null
        else -> true
    }

    fun matches(words: String) = listOf(title, summary, id).any { it.contains(words, ignoreCase = true) }

    companion object {
        /** Plex writes choices as "0:Never|1:Always", or just "a|b". */
        fun parseOptions(text: String) = text.split("|").filter { it.isNotEmpty() }.map { part ->
            val value = part.substringBefore(":")
            value to part.substringAfter(":", value).ifEmpty { value }
        }
    }
}

/** Something playing on the server right now, on any device. */
data class PlexSession(val sessionID: String?, val title: String, val user: String, val player: String, val state: String) {
    constructor(j: JSONObject) : this(
        // What stopping it needs; null when the server doesn't say.
        sessionID = j.optJSONObject("Session")?.str("id"),
        title = listOfNotNull(j.str("grandparentTitle"), j.str("title")).joinToString(" · "),
        user = j.optJSONObject("User")?.str("title") ?: "Someone",
        player = j.optJSONObject("Player")?.let { it.str("title") ?: it.str("product") } ?: "a player",
        state = j.optJSONObject("Player")?.str("state") ?: "playing",
    )
}

/** Plex's number for this kind of item, which editing needs. */
val PlexItem.editType get() = mapOf("movie" to 1, "show" to 2, "season" to 3, "episode" to 4, "collection" to 18)[type]
val PlexItem.canBeManaged get() = isPlaylist || editType != null

/** What deleting this really does, for the confirmation. */
val PlexItem.deleteWarning: String
    get() {
        when (type) {
            "playlist" -> return "This deletes the playlist. The videos in it stay in your library."
            "collection" -> return "This deletes the collection. The videos in it stay in your library."
            "show", "season" -> {
                val what = when (val count = leafCount ?: 0) {
                    0 -> "every episode file"
                    1 -> "its 1 episode file"
                    else -> "all $count episode files"
                }
                return "This deletes $what from the server's disk. You can't undo it."
            }
        }
        val files = media.flatMap { it.parts }.mapNotNull { it.file }
        val what = if (files.size > 1) "all ${files.size} of its files" else "the video file"
        return (listOf("This deletes $what from the server's disk. You can't undo it.") + files.take(3)).joinToString("\n\n")
    }

suspend fun PlexServer.settings() = get("/:/prefs").json.list("Setting").map(::PlexSetting).filter { it.id.isNotEmpty() && !it.hidden }
suspend fun PlexServer.changeSetting(id: String, value: String) = send("/:/prefs", listOf(id to value), "PUT")
suspend fun PlexServer.sessions() = get("/status/sessions").json.list("Metadata").map(::PlexSession)

/** Plex shows [reason] on the other device. */
suspend fun PlexServer.stopSession(id: String, reason: String) = send("/status/sessions/terminate", listOf("sessionId" to id, "reason" to reason))

/**
 * Changes the title and summary shown in the library, and locks them so a refresh keeps them.
 * The file on disk keeps its name.
 */
suspend fun PlexServer.edit(item: PlexItem, title: String, summary: String) {
    if (item.isPlaylist) return send("/playlists/${item.ratingKey}", listOf("title" to title, "summary" to summary), "PUT")
    // Items in lists don't always say which library they're in.
    val section = item.librarySectionID ?: metadata(item.ratingKey).librarySectionID
    val type = item.editType
    if (section == null || type == null) throw PlexException("This can't be edited.")
    send(
        "/library/sections/$section/all",
        listOf(
            "type" to "$type",
            "id" to item.ratingKey,
            "title.value" to title,
            "title.locked" to "1",
            "summary.value" to summary,
            "summary.locked" to "1",
        ),
        "PUT",
    )
}

/** Deletes a video, season or show with its files, or a playlist or collection without them. */
suspend fun PlexServer.delete(item: PlexItem) {
    val path = if (item.isPlaylist) "/playlists/" else if (item.isCollection) "/library/collections/" else "/library/metadata/"
    try {
        send(path + item.ratingKey, method = "DELETE")
    } catch (e: PlexException) {
        if (e.status !in 400..499 || e.status == 401 || e.status == 404) throw e
        throw PlexException(
            "$name didn't allow it (HTTP ${e.status}). Deleting has to be allowed on the server: " +
                "Settings → Server Settings → Library → “Allow media deletion”.",
            e.status,
        )
    }
}

suspend fun PlexServer.refreshMetadata(ratingKey: String) = send("/library/metadata/$ratingKey/refresh", method = "PUT")
suspend fun PlexServer.analyze(ratingKey: String) = send("/library/metadata/$ratingKey/analyze", method = "PUT")

/** Looks for new, moved and removed files. With [everything], also downloads all the details again. */
suspend fun PlexServer.scan(section: String, everything: Boolean = false) =
    send("/library/sections/$section/refresh", if (everything) listOf("force" to "1") else emptyList())

/** Forgets items whose files have gone. */
suspend fun PlexServer.emptyTrash(section: String) = send("/library/sections/$section/emptyTrash", method = "PUT")
