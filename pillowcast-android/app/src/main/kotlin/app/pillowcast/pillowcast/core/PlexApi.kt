package app.pillowcast.pillowcast.core

import android.os.Build
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.runInterruptible
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import org.json.JSONTokener
import java.io.IOException
import java.io.InterruptedIOException
import java.net.URLEncoder
import java.util.UUID
import java.util.concurrent.TimeUnit

class PlexException(message: String, val status: Int = 0) : Exception(message)

typealias Query = List<Pair<String, String>>

fun encodeQuery(items: Query) = items.joinToString("&") { (k, v) -> "${URLEncoder.encode(k, "UTF-8")}=${URLEncoder.encode(v, "UTF-8")}" }

/** Who is asking: every request carries these headers so the server and plex.tv know the app and device. */
object PlexIdentity {
    const val PRODUCT = "Pillowcast"
    var version = "1.0.0"
    var deviceKind = "Phone"

    /** plex.tv, or a test server standing in for it. */
    var plexTv = "https://plex.tv"
    var appPlexTv = "https://app.plex.tv"

    val clientIdentifier: String
        get() {
            val key = "plexClientIdentifier"
            Prefs.stringOrNull(key)?.takeIf { it.isNotEmpty() }?.let { return it }
            return UUID.randomUUID().toString().also { Prefs.set(key, it) }
        }

    /** Header values must be plain ASCII. */
    private val deviceName get() = Build.MODEL.orEmpty().filter { it in ' '..'~' }.ifEmpty { "Android $deviceKind" }

    val headers
        get() = mapOf(
            "X-Plex-Client-Identifier" to clientIdentifier,
            "X-Plex-Product" to PRODUCT,
            "X-Plex-Version" to version,
            "X-Plex-Platform" to "Android",
            "X-Plex-Platform-Version" to Build.VERSION.RELEASE.filter { it in ' '..'~' },
            "X-Plex-Device" to deviceKind,
            "X-Plex-Device-Name" to deviceName,
            "X-Plex-Provides" to "player",
        )
}

object Http {
    val client: OkHttpClient = OkHttpClient.Builder().connectTimeout(10, TimeUnit.SECONDS).readTimeout(20, TimeUnit.SECONDS).build()

    suspend fun data(
        url: String,
        method: String = "GET",
        token: String? = null,
        seconds: Long = 20,
        extraHeaders: Map<String, String> = emptyMap(),
    ): ByteArray {
        val request = try {
            Request.Builder().url(url).apply {
                header("Accept", "application/json")
                PlexIdentity.headers.forEach { (k, v) -> header(k, v) }
                extraHeaders.forEach { (k, v) -> header(k, v) }
                if (token != null) header("X-Plex-Token", token)
                method(method, if (method == "POST" || method == "PUT") ByteArray(0).toRequestBody() else null)
            }.build()
        } catch (_: IllegalArgumentException) {
            throw PlexException("That address isn't valid.")
        }
        val call = client.newBuilder().callTimeout(seconds, TimeUnit.SECONDS).build().newCall(request)
        return try {
            runInterruptible(Dispatchers.IO) {
                call.execute().use { response ->
                    if (!response.isSuccessful) {
                        throw PlexException(
                            if (response.code == 401) "Your Plex sign-in has expired. Please sign in again."
                            else "The server answered with an error (HTTP ${response.code}).",
                            response.code,
                        )
                    }
                    response.body.bytes()
                }
            }
        } catch (_: InterruptedIOException) {
            throw PlexException("The server took too long to answer.")
        } catch (e: IOException) {
            throw PlexException("Couldn't reach the server (${e.message ?: "no connection"}).")
        }
    }

    suspend fun json(url: String, method: String = "GET", token: String? = null): Any {
        val text = String(data(url, method, token))
        if (text.isBlank()) return JSONObject()
        return try {
            JSONTokener(text).nextValue()
        } catch (_: JSONException) {
            throw PlexException("The server sent a response Pillowcast couldn't read.")
        }
    }

    suspend fun obj(url: String, method: String = "GET", token: String? = null) = json(url, method, token) as? JSONObject ?: JSONObject()
}

/** plex.tv: sign-in, the account's servers, Plex Home profiles. */
object PlexTV {
    private val base get() = PlexIdentity.plexTv

    /** [strong] PINs are long codes for the browser sign-in; short ones are typed at plex.tv/link (TVs). */
    suspend fun createPin(strong: Boolean) = PlexPin(Http.obj("$base/api/v2/pins${if (strong) "?strong=true" else ""}", "POST"))

    suspend fun checkPin(id: Long) = PlexPin(Http.obj("$base/api/v2/pins/$id"))

    fun authURL(code: String) = "${PlexIdentity.appPlexTv}/auth#?" + encodeQuery(
        listOf("clientID" to PlexIdentity.clientIdentifier, "code" to code, "context[device][product]" to PlexIdentity.PRODUCT),
    )

    suspend fun user(token: String) = PlexUser(Http.obj("$base/api/v2/user", token = token))

    suspend fun resources(token: String): List<PlexResource> =
        (Http.json("$base/api/v2/resources?includeHttps=1&includeRelay=1&includeIPv6=1", token = token) as? JSONArray)?.objects().orEmpty().map(::PlexResource)

    /** The account's Plex Home profiles: v2 JSON, falling back to the older XML endpoint. */
    suspend fun homeUsers(token: String): List<PlexHomeUser> {
        runCatching { Http.obj("$base/api/v2/home/users", token = token).list("users").map(::PlexHomeUser) }
            .getOrNull()?.takeIf { it.isNotEmpty() }?.let { return it }
        val text = String(Http.data("$base/api/home/users", token = token))
        return xmlElements(text, "User").map { PlexHomeUser(JSONObject(it)) }
    }

    /** Switches to another Plex Home profile and returns that profile's token. */
    suspend fun switchHomeUser(user: PlexHomeUser, pin: String?, token: String): String {
        val suffix = if (pin.isNullOrEmpty()) "" else "?" + encodeQuery(listOf("pin" to pin))
        var last = PlexException("Plex didn't switch profiles.")
        for (endpoint in listOf("$base/api/v2/home/users/${user.uuid}/switch", "$base/api/home/users/${user.id}/switch")) {
            try {
                tokenIn(String(Http.data(endpoint + suffix, "POST", token)))?.let { return it }
            } catch (e: PlexException) {
                if (e.status in listOf(401, 403, 422)) {
                    throw PlexException(if (pin.isNullOrEmpty()) "${user.title} is protected with a PIN." else "That PIN isn't right.")
                }
                last = e
            }
        }
        throw last
    }

    private fun tokenIn(text: String): String? {
        val names = listOf("authToken", "authenticationToken")
        runCatching { JSONObject(text) }.getOrNull()?.let { j -> names.firstNotNullOfOrNull { j.str(it)?.ifEmpty { null } }?.let { return it } }
        return xmlElements(text, null).firstNotNullOfOrNull { e -> names.firstNotNullOfOrNull { e[it]?.ifEmpty { null } } }
    }
}

/** The attributes of each element named [name] (any element when null) in a small XML document. */
fun xmlElements(xml: String, name: String?): List<Map<String, String>> {
    val tag = Regex("""<([A-Za-z_][\w:.-]*)((?:\s+[\w:.-]+\s*=\s*"[^"]*")*)\s*/?>""")
    val attribute = Regex("""([\w:.-]+)\s*=\s*"([^"]*)"""")
    fun unescape(s: String) = s.replace("&quot;", "\"").replace("&apos;", "'").replace("&lt;", "<").replace("&gt;", ">").replace("&amp;", "&")
    return tag.findAll(xml).filter { name == null || it.groupValues[1] == name }.map { m ->
        attribute.findAll(m.groupValues[2]).associate { it.groupValues[1] to unescape(it.groupValues[2]) }
    }.toList()
}

enum class StreamQuality(val key: String, val title: String, val maxBitrate: Int?, val resolution: String) {
    ORIGINAL("original", "Maximum (play the original file)", null, "3840x2160"),
    MBPS20("mbps20", "20 Mbps, 1080p", 20000, "1920x1080"),
    MBPS12("mbps12", "12 Mbps, 1080p", 12000, "1920x1080"),
    MBPS8("mbps8", "8 Mbps, 1080p", 8000, "1920x1080"),
    MBPS4("mbps4", "4 Mbps, 720p", 4000, "1280x720"),
    MBPS2("mbps2", "2 Mbps, 720p", 2000, "1280x720");

    companion object {
        val current get() = entries.firstOrNull { it.key == Prefs.string(Prefs.QUALITY) } ?: ORIGINAL
    }
}

/** A connected media server. */
data class PlexServer(
    val name: String,
    val machineID: String,
    val baseURL: String,
    val token: String,
    val isLocal: Boolean = false,
    val owned: Boolean = false,
) {
    class Container(val json: JSONObject, private val server: PlexServer) {
        val items get() = json.list("Metadata").map { PlexItem.from(it, server.machineID) }.filter { it.ratingKey.isNotEmpty() }
        val total get() = json.int("totalSize") ?: json.int("size") ?: json.list("Metadata").size
        val libraries get() = json.list("Directory").map { PlexLibrary(it, server.machineID) }
        val hubs
            get() = json.list("Hub").map { h ->
                PlexHub(
                    title = h.str("title").orEmpty(),
                    identifier = h.str("hubIdentifier").orEmpty(),
                    items = h.list("Metadata").map { PlexItem.from(it, server.machineID) }.filter { it.ratingKey.isNotEmpty() },
                    serverID = server.machineID,
                    serverName = server.name,
                )
            }
    }

    fun url(path: String, query: Query = emptyList(), includeToken: Boolean = false): String {
        val items = if (includeToken) query + ("X-Plex-Token" to token) else query
        val text = baseURL.trimEnd('/') + if (path.startsWith("/")) path else "/$path"
        return if (items.isEmpty()) text else text + (if ("?" in path) "&" else "?") + encodeQuery(items)
    }

    suspend fun get(path: String, query: Query = emptyList()) =
        Container(Http.obj(url(path, query), token = token).optJSONObject("MediaContainer") ?: JSONObject(), this)

    suspend fun send(path: String, query: Query = emptyList(), method: String = "GET") {
        Http.data(url(path, query), method, token)
    }

    suspend fun isReachable(seconds: Long = 5) = runCatching { Http.data(url("/identity"), token = token, seconds = seconds) }.isSuccess

    suspend fun libraries() = get("/library/sections").libraries
    suspend fun homeHubs() = get("/hubs", listOf("count" to "16")).hubs

    suspend fun libraryItems(section: String, sort: String = "titleSort", unwatchedOnly: Boolean = false, start: Int = 0, size: Int = 60): Pair<List<PlexItem>, Int> {
        val query = mutableListOf("sort" to sort, "X-Plex-Container-Start" to "$start", "X-Plex-Container-Size" to "$size")
        if (unwatchedOnly) query += "unwatched" to "1"
        val c = get("/library/sections/$section/all", query)
        return c.items to c.total
    }

    /** What you've played most in a library. */
    suspend fun mostPlayed(section: String) = libraryItems(section, sort = "viewCount:desc", size = 10).first.filter { (it.viewCount ?: 0) > 0 }

    suspend fun metadata(ratingKey: String) = get("/library/metadata/$ratingKey", listOf("includeMarkers" to "1")).items.firstOrNull()
        ?: throw PlexException("That item is no longer on the server.")

    suspend fun children(ratingKey: String) = get("/library/metadata/$ratingKey/children").items
    suspend fun allLeaves(ratingKey: String) = get("/library/metadata/$ratingKey/allLeaves").items

    suspend fun search(text: String) = get("/hubs/search", listOf("query" to text, "limit" to "30")).hubs.flatMap { it.items }
        .filter { it.type in listOf("movie", "show", "season", "episode") }.distinctBy { it.ratingKey }

    /** "More Like This". */
    suspend fun related(ratingKey: String): List<PlexItem> {
        val c = get("/library/metadata/$ratingKey/related", listOf("count" to "24"))
        return (c.hubs.flatMap { it.items } + c.items).filter { it.type in listOf("movie", "show") && it.ratingKey != ratingKey }.distinctBy { it.ratingKey }
    }

    suspend fun extras(ratingKey: String) = get("/library/metadata/$ratingKey/extras").items.filter { it.type == "clip" }
    suspend fun collections(section: String) = get("/library/sections/$section/collections").items
    suspend fun playlists() = get("/playlists", listOf("playlistType" to "video")).items.filter { it.isPlaylist }
    suspend fun playlistItems(ratingKey: String) = get("/playlists/$ratingKey/items").items
    suspend fun items(path: String) = get(path).items
    suspend fun itemsWithActor(section: String, actorID: Int) = get("/library/sections/$section/all", listOf("actor" to "$actorID")).items

    /** Timeline preview thumbnails, in Roku's BIF format. */
    suspend fun previewThumbnails(partID: Int) = Http.data(url("/library/parts/$partID/indexes/sd"), token = token, seconds = 60)

    suspend fun setWatched(ratingKey: String, watched: Boolean) =
        send(if (watched) "/:/scrobble" else "/:/unscrobble", listOf("identifier" to LIBRARY, "key" to ratingKey))

    /** Sets where a video resumes from, without playing it. */
    suspend fun setProgress(ratingKey: String, seconds: Double) =
        send("/:/progress", listOf("key" to ratingKey, "identifier" to LIBRARY, "time" to "${(seconds * 1000).toLong()}", "state" to "stopped"))

    /** Saves the audio / subtitle choice on the server. A subtitle ID of 0 turns subtitles off. */
    suspend fun selectStreams(partID: Int, audioID: Int? = null, subtitleID: Int? = null) = send(
        "/library/parts/$partID",
        listOfNotNull("allParts" to "1", audioID?.let { "audioStreamID" to "$it" }, subtitleID?.let { "subtitleStreamID" to "$it" }),
        "PUT",
    )

    /** Tells the server where playback is: drives Continue Watching and watched status. */
    suspend fun reportTimeline(ratingKey: String, state: String, timeMs: Long, durationMs: Long, session: String) {
        val query = listOf(
            "ratingKey" to ratingKey,
            "key" to "/library/metadata/$ratingKey",
            "state" to state,
            "time" to "$timeMs",
            "duration" to "$durationMs",
            "playbackTime" to "$timeMs",
            "hasMDE" to "1",
        )
        runCatching { Http.data(url("/:/timeline", query), token = token, extraHeaders = mapOf("X-Plex-Session-Identifier" to session)) }
    }

    suspend fun stopTranscode(session: String) {
        runCatching { send("/video/:/transcode/universal/stop", listOf("session" to session)) }
    }

    fun imageURL(path: String?, width: Int, height: Int): String? = when {
        path.isNullOrEmpty() -> null
        path.startsWith("http") -> path
        else -> url(
            "/photo/:/transcode",
            listOf("width" to "$width", "height" to "$height", "minSize" to "1", "upscale" to "1", "url" to path),
            includeToken = true,
        )
    }

    fun directPlayURL(part: PlexPart) = part.key?.ifEmpty { null }?.let { url(it, includeToken = true) }

    /** An HLS stream from Plex's transcoder, for a lower quality or a format this device can't play. */
    fun transcodeURL(ratingKey: String, session: String, quality: StreamQuality) = url(
        "/video/:/transcode/universal/start.m3u8",
        buildList {
            add("path" to "/library/metadata/$ratingKey")
            add("mediaIndex" to "0")
            add("partIndex" to "0")
            add("protocol" to "hls")
            add("fastSeek" to "1")
            add("copyts" to "1")
            add("directPlay" to "0")
            add("directStream" to "1")
            add("directStreamAudio" to "1")
            add("subtitles" to "auto")
            // Used when the server burns subtitles into the picture.
            add("subtitleSize" to "${Prefs.int(Prefs.SUBTITLE_SIZE)}")
            add("audioBoost" to "100")
            add("location" to if (isLocal) "lan" else "wan")
            add("session" to session)
            add("X-Plex-Session-Identifier" to session)
            add("X-Plex-Client-Identifier" to PlexIdentity.clientIdentifier)
            add("X-Plex-Product" to PlexIdentity.PRODUCT)
            add("X-Plex-Version" to PlexIdentity.version)
            add("X-Plex-Platform" to "Chrome")
            add("X-Plex-Device" to PlexIdentity.deviceKind)
            if (quality.maxBitrate != null) {
                add("maxVideoBitrate" to "${quality.maxBitrate}")
                add("videoBitrate" to "${quality.maxBitrate}")
                add("videoResolution" to quality.resolution)
                add("videoQuality" to "100")
            }
        },
        includeToken = true,
    )

    fun streamHeaders(session: String) = PlexIdentity.headers + mapOf("X-Plex-Token" to token, "X-Plex-Session-Identifier" to session)

    private companion object {
        const val LIBRARY = "com.plexapp.plugins.library"
    }
}

/** Picks the best address for a server. */
object PlexConnector {
    suspend fun connect(resource: PlexResource, userToken: String, preferredURI: String? = null): PlexServer {
        val token = resource.accessToken ?: userToken
        val known = resource.connections.filter { it.uri.isNotEmpty() }
        val candidates = known.filter { !it.ipv6 }.ifEmpty { known }
        if (candidates.isEmpty()) throw PlexException("${resource.name} didn't publish any addresses to connect to.")

        fun server(c: PlexConnection) = PlexServer(resource.name, resource.clientIdentifier, c.uri, token, c.local && !c.relay, resource.owned)

        // The address that worked last time is usually still right.
        candidates.firstOrNull { it.uri == preferredURI }?.let { if (server(it).isReachable(4)) return server(it) }

        // Try every address at once; a local one wins immediately, others wait for the rest.
        val best = coroutineScope {
            val answers = Channel<PlexConnection?>(Channel.UNLIMITED)
            val jobs = candidates.map { c -> launch { answers.send(c.takeIf { server(it).isReachable(8) }) } }
            var best: PlexConnection? = null
            for (i in candidates.indices) {
                val answer = answers.receive() ?: continue
                if (best == null || answer.rank < best.rank) best = answer
                if (best.rank <= 1) break
            }
            jobs.forEach { it.cancel() }
            best
        }
        return server(best ?: throw PlexException("None of ${resource.name}'s addresses answered. Check that the server is running and reachable."))
    }
}

/** Runs [work] for each at once; the ones that fail are left out. */
suspend fun <A, B> Iterable<A>.gather(work: suspend (A) -> B): List<B> =
    coroutineScope { map { async { runCatching { work(it) } } }.mapNotNull { it.await().getOrNull() } }
