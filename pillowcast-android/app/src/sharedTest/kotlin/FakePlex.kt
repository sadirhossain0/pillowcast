package app.pillowcast.pillowcast

import mockwebserver3.Dispatcher
import mockwebserver3.MockResponse
import mockwebserver3.MockWebServer
import mockwebserver3.RecordedRequest
import okhttp3.HttpUrl
import okio.Buffer
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList

/**
 * A stand-in for plex.tv and one Plex Media Server, so tests can sign in, browse and play without a Plex account.
 * It serves both from one local port.
 *
 * Library:
 *   Movies (section 1): "Moonlight Drive" (100), "The Quiet Harbor" (101)
 *   TV Shows (section 2): "Sleepy Hollow Lane" (200), season 1 (201), episodes 211–213
 *   Playlist "Wind Down" (300)
 * Every video is the same 40-second clip. Episode 211 has an intro at 2–8 s and credits from 34 s.
 */
class FakePlex {
    companion object {
        const val MACHINE = "fake-server-1"
        const val NAME = "Bedroom Server"
        const val ACCOUNT = "account-token"
        const val KIDS = "kids-token"
        private fun file(name: String) = FakePlex::class.java.classLoader!!.getResourceAsStream(name)!!.use { it.readBytes() }
        private val video by lazy { file("sample.mp4") }
        private val poster by lazy { file("sample.png") }
    }

    private val server = MockWebServer().apply {
        dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest) = answer(request)
        }
        start()
    }
    val base = server.url("/").toString().trimEnd('/')
    fun close() = server.close()

    /** The PIN is approved on this many checks. */
    var approveOnCheck = 1
    private var pinChecks = 0

    /** Every request, as "METHOD /path?query". */
    val requests = CopyOnWriteArrayList<String>()
    val timelines = CopyOnWriteArrayList<Map<String, String>>()
    val scrobbled = CopyOnWriteArrayList<String>()
    val unscrobbled = CopyOnWriteArrayList<String>()

    /** By ratingKey. */
    val watched: MutableSet<String> = ConcurrentHashMap.newKeySet()
    val offsets = ConcurrentHashMap(mapOf("212" to 12000L))
    val prefs = ConcurrentHashMap(
        mapOf("FriendlyName" to NAME, "allowMediaDeletion" to "true", "ScannerLowPriority" to "false", "TranscoderQuality" to "0"),
    )
    val edits = ConcurrentHashMap<String, Pair<String, String>>()
    val deleted: MutableSet<String> = ConcurrentHashMap.newKeySet()

    /** Set to have the media server refuse everything, as if it were asleep. */
    @Volatile var asleep = false

    fun count(text: String) = requests.count { text in it }

    // Data

    private fun obj(vararg pairs: Pair<String, Any?>) = JSONObject().apply { for ((k, v) in pairs) if (v != null) put(k, v) }
    private fun arr(items: List<Any>) = JSONArray(items)

    private fun media(rk: String) = arr(
        listOf(
            obj(
                "duration" to 40000, "container" to "mp4", "videoCodec" to "h264", "audioCodec" to "aac", "videoResolution" to "sd",
                "Part" to arr(
                    listOf(
                        obj(
                            "id" to rk.toInt() * 10, "key" to "/library/parts/${rk}0/file.mp4", "file" to "/media/$rk.mp4",
                            "container" to "mp4", "duration" to 40000,
                            "Stream" to arr(
                                listOf(
                                    obj("id" to 1, "streamType" to 1, "codec" to "h264", "displayTitle" to "160p (H.264)"),
                                    obj("id" to 2, "streamType" to 2, "codec" to "aac", "displayTitle" to "English (AAC Mono)", "selected" to true),
                                    obj("id" to 3, "streamType" to 3, "codec" to "srt", "displayTitle" to "English (SRT)", "key" to "/library/streams/3"),
                                ),
                            ),
                        ),
                    ),
                ),
            ),
        ),
    )

    private fun movie(rk: String, title: String, year: Int, summary: String) = obj(
        "ratingKey" to rk, "key" to "/library/metadata/$rk", "type" to "movie", "title" to title, "year" to year, "summary" to summary,
        "thumb" to "/library/metadata/$rk/thumb/1", "art" to "/library/metadata/$rk/art/1", "duration" to 40000, "contentRating" to "PG",
        "librarySectionID" to 1, "Genre" to arr(listOf(obj("tag" to "Drama"))),
        "Role" to arr(listOf(obj("id" to 501, "tag" to "Ada Lune", "role" to "The Driver"))),
        "Director" to arr(listOf(obj("tag" to "Sam Night"))),
        "viewCount" to if (rk in watched) 1 else null, "viewOffset" to offsets[rk], "Media" to media(rk),
    )

    private val movies get() = listOf(
        movie("100", "Moonlight Drive", 2021, "A slow drive through a sleeping city."),
        movie("101", "The Quiet Harbor", 2019, "Boats, fog and not much else."),
    )

    private val seen get() = listOf("211", "212", "213").count { it in watched }
    private val show get() = obj(
        "ratingKey" to "200", "key" to "/library/metadata/200/children", "type" to "show", "title" to "Sleepy Hollow Lane", "year" to 2024,
        "summary" to "A gentle show about a very quiet street.", "thumb" to "/library/metadata/200/thumb/1", "art" to "/library/metadata/200/art/1",
        "leafCount" to 3, "viewedLeafCount" to seen, "childCount" to 1, "librarySectionID" to 2,
    )
    private val season get() = obj(
        "ratingKey" to "201", "key" to "/library/metadata/201/children", "parentRatingKey" to "200", "type" to "season", "title" to "Season 1",
        "parentTitle" to "Sleepy Hollow Lane", "index" to 1, "thumb" to "/library/metadata/201/thumb/1", "leafCount" to 3, "viewedLeafCount" to seen,
    )

    private fun episode(n: Int): JSONObject {
        val rk = "${210 + n}"
        return obj(
            "ratingKey" to rk, "key" to "/library/metadata/$rk", "parentRatingKey" to "201", "grandparentRatingKey" to "200", "type" to "episode",
            "title" to listOf("The Porch Light", "Crickets", "Last Bus Home")[n - 1], "grandparentTitle" to "Sleepy Hollow Lane",
            "parentTitle" to "Season 1", "index" to n, "parentIndex" to 1, "librarySectionID" to 2, "summary" to "Episode $n.",
            "thumb" to "/library/metadata/$rk/thumb/1", "grandparentThumb" to "/library/metadata/200/thumb/1",
            "grandparentArt" to "/library/metadata/200/art/1", "duration" to 40000,
            "viewCount" to if (rk in watched) 1 else null, "viewOffset" to offsets[rk],
            "Marker" to if (n != 1) null else arr(
                listOf(
                    obj("id" to 1, "type" to "intro", "startTimeOffset" to 2000, "endTimeOffset" to 8000),
                    obj("id" to 2, "type" to "credits", "startTimeOffset" to 34000, "endTimeOffset" to 40000, "final" to true),
                ),
            ),
            "Media" to media(rk),
        )
    }

    private val episodes get() = (1..3).map(::episode)
    private val playlist = obj(
        "ratingKey" to "300", "key" to "/playlists/300/items", "type" to "playlist", "title" to "Wind Down", "playlistType" to "video",
        "leafCount" to 2, "composite" to "/playlists/300/composite/1",
    )

    private fun metadata(rk: String) = (movies + show + season + episodes + playlist).firstOrNull { it.getString("ratingKey") == rk }

    // Serving

    private fun json(body: Any, status: Int = 200) =
        MockResponse.Builder().code(status).setHeader("Content-Type", "application/json").body(body.toString()).build()

    private fun empty(status: Int = 200) = MockResponse(code = status)
    private fun container(vararg pairs: Pair<String, Any?>) = json(obj("MediaContainer" to obj(*pairs)))
    private fun items(all: List<JSONObject>): MockResponse {
        val left = all.filter { it.getString("ratingKey") !in deleted }.onEach { item ->
            edits[item.getString("ratingKey")]?.let { (title, summary) -> item.put("title", title).put("summary", summary) }
        }
        return container("size" to left.size, "totalSize" to left.size, "Metadata" to arr(left))
    }

    private fun bytes(data: ByteArray, type: String, status: Int = 200) =
        MockResponse.Builder().code(status).setHeader("Content-Type", type).body(Buffer().write(data))

    private fun answer(request: RecordedRequest): MockResponse {
        val url = request.url
        requests += "${request.method} ${url.encodedPath}${url.encodedQuery?.let { "?$it" }.orEmpty()}"
        val token = request.headers["X-Plex-Token"] ?: url.queryParameter("X-Plex-Token")
        return plexTv(request.method, url, token) ?: when {
            asleep -> empty(503)
            token != ACCOUNT && token != KIDS -> empty(401)
            else -> mediaServer(request, url)
        }
    }

    private fun plexTv(method: String, url: HttpUrl, token: String?): MockResponse? {
        val path = url.encodedPath
        when (path) {
            "/api/v2/pins" -> {
                pinChecks = 0
                return json(obj("id" to 4242, "code" to if (url.queryParameter("strong") == "true") "longstrongcode" else "ZZZZ"), 201)
            }
            "/api/v2/pins/4242" -> return json(obj("id" to 4242, "code" to "ZZZZ", "authToken" to if (++pinChecks >= approveOnCheck) ACCOUNT else null))
            "/auth" -> return empty()
        }
        if (!path.startsWith("/api/")) return null
        if (token != ACCOUNT && token != KIDS) return empty(401)
        return when (path) {
            "/api/v2/user" -> json(obj("username" to "sleeper", "title" to if (token == KIDS) "Kids" else "Test Sleeper", "uuid" to "u-1"))
            "/api/v2/resources" -> json(
                arr(
                    listOf(
                        obj(
                            "name" to NAME, "provides" to "server", "clientIdentifier" to MACHINE, "accessToken" to token, "owned" to true,
                            "connections" to arr(listOf(obj("uri" to base, "protocol" to "http", "local" to true, "relay" to false, "IPv6" to false))),
                        ),
                        obj("name" to "Living Room TV", "provides" to "player", "clientIdentifier" to "tv-1", "connections" to JSONArray()),
                    ),
                ),
            )
            "/api/v2/home/users" -> json(
                obj(
                    "users" to arr(
                        listOf(
                            obj("id" to 1, "uuid" to "u-1", "title" to "Test Sleeper", "admin" to true, "protected" to false),
                            obj("id" to 2, "uuid" to "u-kids", "title" to "Kids", "admin" to false, "protected" to true),
                        ),
                    ),
                ),
            )
            "/api/v2/home/users/u-kids/switch" -> if (url.queryParameter("pin") == "1234") json(obj("authToken" to KIDS)) else empty(403)
            "/api/v2/home/users/u-1/switch" -> json(obj("authToken" to ACCOUNT))
            else -> empty(404)
        }.also { check(method.isNotEmpty()) }
    }

    private fun mediaServer(request: RecordedRequest, url: HttpUrl): MockResponse {
        val path = url.encodedPath
        val method = request.method
        fun q(name: String) = url.queryParameter(name)
        val item = Regex("""/(?:library/metadata|playlists)/(\d+)(/.*)?""").matchEntire(path)
        val rk = item?.groupValues?.get(1).orEmpty()
        val sub = item?.groupValues?.get(2).orEmpty()
        return when {
            path == "/identity" -> container("machineIdentifier" to MACHINE)
            path == "/library/sections" -> container(
                "Directory" to arr(
                    listOf(
                        obj("key" to "1", "title" to "Movies", "type" to "movie"),
                        obj("key" to "2", "title" to "TV Shows", "type" to "show"),
                        obj("key" to "3", "title" to "Music", "type" to "artist"),
                    ),
                ),
            )
            path == "/hubs" -> container(
                "Hub" to arr(
                    listOf(
                        obj("title" to "Continue Watching", "hubIdentifier" to "home.continue", "Metadata" to arr(offsets.keys.mapNotNull(::metadata))),
                        obj("title" to "Recently Added Movies", "hubIdentifier" to "home.movies.recent", "Metadata" to arr(movies)),
                        obj("title" to "Recently Added TV", "hubIdentifier" to "home.television.recent", "Metadata" to arr(listOf(show))),
                    ),
                ),
            )
            method == "PUT" && path.matches(Regex("""/library/sections/\d+/all""")) -> {
                edits[q("id")!!] = q("title.value")!! to q("summary.value")!!
                empty()
            }
            path.matches(Regex("""/library/sections/\d+/all""")) -> {
                val all = if ("/2/" in path) listOf(show) else movies
                if (q("sort") == "viewCount:desc") all.forEachIndexed { i, m -> m.put("viewCount", 9 - i) }
                items(if (q("actor") in listOf(null, "501")) all else emptyList())
            }
            path.endsWith("/collections") -> items(emptyList())
            path == "/hubs/search" -> {
                val hits = (movies + show + episodes).filter { it.getString("title").contains(q("query").orEmpty(), ignoreCase = true) }
                container("Hub" to arr(listOf(obj("title" to "Results", "hubIdentifier" to "search", "Metadata" to arr(hits)))))
            }
            path == "/playlists" -> items(listOf(playlist))
            path == "/playlists/300/items" -> items(listOf(movies[0], episode(3)))

            // Managing the server
            path == "/:/prefs" && method == "PUT" -> {
                for (name in url.queryParameterNames) if (prefs.containsKey(name)) prefs[name] = q(name)!!
                empty()
            }
            path == "/:/prefs" -> container("Setting" to arr(settings()))
            path == "/status/sessions" -> container(
                "Metadata" to arr(
                    listOf(
                        obj(
                            "sessionKey" to "7", "title" to "Crickets", "grandparentTitle" to "Sleepy Hollow Lane", "User" to obj("title" to "Robin"),
                            "Player" to obj("title" to "Bedroom TV", "state" to "paused"), "Session" to obj("id" to "abc"),
                        ),
                    ),
                ),
            )
            path == "/status/sessions/terminate" || path.matches(Regex("""/library/sections/\d+/(refresh|emptyTrash)""")) -> empty()
            item != null && method == "PUT" && sub.isNotEmpty() -> empty()
            item != null && method == "PUT" -> {
                edits[rk] = q("title").orEmpty() to q("summary").orEmpty()
                empty()
            }
            item != null && method == "DELETE" -> if (prefs["allowMediaDeletion"] != "true") empty(403) else {
                deleted += rk
                empty()
            }

            path == "/photo/:/transcode" || Regex("/(thumb|art|composite)/").containsMatchIn(sub) -> bytes(picture(q("url") ?: path), "image/png").build()
            sub == "/children" -> items(if (rk == "200") listOf(season) else if (rk == "201") episodes else emptyList())
            sub == "/allLeaves" -> items(if (rk == "200" || rk == "201") episodes else emptyList())
            sub.isNotEmpty() -> container("size" to 0)
            item != null -> metadata(rk)?.takeIf { rk !in deleted }?.let { items(listOf(it)) } ?: empty(404)

            path == "/:/timeline" -> {
                timelines += url.queryParameterNames.associateWith { q(it).orEmpty() }
                q("time")?.toLongOrNull()?.let { offsets[q("ratingKey")!!] = it }
                empty()
            }
            path == "/:/scrobble" -> {
                scrobbled += q("key")!!
                watched += q("key")!!
                offsets.remove(q("key"))
                empty()
            }
            path == "/:/unscrobble" -> {
                unscrobbled += q("key")!!
                watched -= q("key")!!
                empty()
            }
            path == "/library/streams/3" -> MockResponse(body = "1\n00:00:00,000 --> 00:00:40,000\nCrickets chirp.\n")
            path.matches(Regex("""/library/parts/\d+/file\.mp4""")) -> clip(request)
            path.matches(Regex("""/library/parts/\d+/indexes/sd""")) -> empty(404)
            else -> if (path.startsWith("/:/") || path.startsWith("/library/parts/") || path.startsWith("/video/")) empty() else empty(404)
        }
    }

    /** What to show for a picture; screenshots replace it with real artwork. */
    var picture: (String) -> ByteArray = { poster }

    private fun settings(): List<JSONObject> {
        fun setting(id: String, label: String, type: String, group: String, advanced: Boolean = false, hidden: Boolean = false, choices: String? = null) = obj(
            "id" to id, "label" to label, "summary" to "About $label.", "type" to type, "group" to group, "advanced" to advanced, "hidden" to hidden,
            // Plex sends real booleans and numbers.
            "value" to when (type) {
                "bool" -> prefs[id] == "true"
                "int" -> prefs[id]!!.toInt()
                else -> prefs[id].orEmpty()
            },
            "enumValues" to choices,
        )
        return listOf(
            setting("FriendlyName", "Friendly name", "text", "general"),
            setting("allowMediaDeletion", "Allow media deletion", "bool", "library"),
            setting("ScannerLowPriority", "Run scanner tasks at a lower priority", "bool", "library", advanced = true),
            setting("TranscoderQuality", "Transcoder quality", "int", "transcoder", choices = "0:Automatic|1:Prefer higher speed|2:Prefer higher quality"),
            setting("SecretThing", "Not for people", "text", "", hidden = true),
        )
    }

    /** The clip with byte ranges, like a real server: players seek with them. */
    private fun clip(request: RecordedRequest): MockResponse {
        val range = request.headers["Range"]?.let { Regex("""bytes=(\d+)-(\d*)""").find(it) }
            ?: return bytes(video, "video/mp4").setHeader("Accept-Ranges", "bytes").build()
        val start = range.groupValues[1].toInt()
        if (start >= video.size) return empty(416)
        val end = (range.groupValues[2].toIntOrNull() ?: Int.MAX_VALUE).coerceAtMost(video.size - 1)
        return bytes(video.copyOfRange(start, end + 1), "video/mp4", 206).setHeader("Content-Range", "bytes $start-$end/${video.size}").build()
    }
}
