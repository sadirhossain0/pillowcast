package app.pillowcast.pillowcast

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.pillowcast.pillowcast.core.DozeRecord
import app.pillowcast.pillowcast.core.PlayRequest
import app.pillowcast.pillowcast.core.PlexConnector
import app.pillowcast.pillowcast.core.PlexException
import app.pillowcast.pillowcast.core.PlexHomeUser
import app.pillowcast.pillowcast.core.PlexItem
import app.pillowcast.pillowcast.core.PlexLibrary
import app.pillowcast.pillowcast.core.PlexResource
import app.pillowcast.pillowcast.core.PlexServer
import app.pillowcast.pillowcast.core.PlexTV
import app.pillowcast.pillowcast.core.PlexUser
import app.pillowcast.pillowcast.core.Prefs
import app.pillowcast.pillowcast.core.SecretStore
import app.pillowcast.pillowcast.core.ShortcutLink
import app.pillowcast.pillowcast.core.SleepCommand
import app.pillowcast.pillowcast.core.SleepJournal
import app.pillowcast.pillowcast.core.SleepMix
import app.pillowcast.pillowcast.core.gather
import app.pillowcast.pillowcast.player.PlayerController
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONObject

/** One of the account's servers and how connecting to it went. */
class ServerState(val resource: PlexResource) {
    var connection by mutableStateOf<PlexServer?>(null)
    var libraries by mutableStateOf(emptyList<PlexLibrary>())
    var isConnecting by mutableStateOf(true)
    var error by mutableStateOf<String?>(null)

    val id get() = resource.clientIdentifier
    val name get() = resource.name
    val isOnline get() = connection != null
}

enum class Phase { STARTING, SIGNED_OUT, AWAITING_APPROVAL, LOADING, READY, FAILED }

/** Sign-in, servers, libraries and profiles: everything the browsing screens need. */
class AppModel(
    val scope: CoroutineScope,
    private val secrets: SecretStore,
    private val newPlayer: (AppModel) -> PlayerController,
    private val openBrowser: (String) -> Unit = {},
) {
    var phase by mutableStateOf(Phase.STARTING)
        private set
    var message by mutableStateOf("")
        private set

    /** While signing in on a TV: the code to type at plex.tv/link. */
    var linkCode by mutableStateOf<String?>(null)
        private set
    var authURL by mutableStateOf<String?>(null)
        private set
    var user by mutableStateOf<PlexUser?>(null)
        private set
    var servers by mutableStateOf(emptyList<ServerState>())
        private set
    var profiles by mutableStateOf(emptyList<PlexHomeUser>())
        private set
    private var activeProfileUUID by mutableStateOf<String?>(null)

    /** Bumped to make screens reload what they show. */
    var refreshID by mutableIntStateOf(0)
        private set

    /** Messages to show once, such as a link that wasn't understood. */
    val notices = mutableStateListOf<String>()

    /** The player that's open. Only one plays at a time. */
    var player by mutableStateOf<PlayerController?>(null)
        private set
    private var pendingSleep: Pair<SleepCommand, Long>? = null

    private var token: String? = null
    private var accountToken: String? = null
    private var pinPoll: Job? = null

    val connectedServers get() = servers.mapNotNull { it.connection }

    /** Servers that didn't answer (not those still connecting). */
    val offlineServers get() = servers.filter { !it.isOnline && !it.isConnecting }
    val libraries get() = servers.flatMap { it.libraries }
    val hasSeveralServers get() = servers.size > 1
    val isSignedIn get() = token != null

    fun serverById(id: String?) = if (id.isNullOrEmpty()) connectedServers.firstOrNull() else connectedServers.firstOrNull { it.machineID == id }
    fun serverFor(item: PlexItem) = serverById(item.serverID)
    fun serverName(id: String) = servers.firstOrNull { it.id == id }?.name

    fun notice(text: String) {
        notices += text
    }

    private fun show(phase: Phase, message: String = "") {
        this.phase = phase
        this.message = message
    }

    // Sign-in

    /** Reads the saved sign-in, then connects. Called once at launch. */
    fun bootstrap() = scope.launch {
        accountToken = secrets.read(TOKEN)?.ifEmpty { null } ?: return@launch show(Phase.SIGNED_OUT)
        activeProfileUUID = Prefs.stringOrNull(ACTIVE_PROFILE)
        val profileToken = activeProfileUUID?.let { secrets.read(PROFILE_TOKEN) }
        token = profileToken ?: accountToken
        if (profileToken == null) activeProfileUUID = null
        loadServers()
    }

    /**
     * Starts sign-in. On a phone, a browser opens at plex.tv; on a TV, a code to type at plex.tv/link appears.
     */
    fun signIn(tv: Boolean) {
        pinPoll?.cancel()
        pinPoll = scope.launch {
            val pin = try {
                PlexTV.createPin(strong = !tv)
            } catch (e: PlexException) {
                return@launch show(Phase.FAILED, "Couldn't start signing in. ${e.message}")
            }
            linkCode = if (tv) pin.code else null
            authURL = if (tv) null else PlexTV.authURL(pin.code)
            show(Phase.AWAITING_APPROVAL)
            authURL?.let(openBrowser)
            val token = withTimeoutOrNull(15 * 60_000L) {
                var found: String? = null
                while (found == null) {
                    delay(2000)
                    found = try {
                        PlexTV.checkPin(pin.id).authToken?.ifEmpty { null }
                    } catch (_: PlexException) {
                        null
                    }
                }
                found
            }
            linkCode = null
            authURL = null
            if (token == null) return@launch show(Phase.SIGNED_OUT)
            secrets.write(TOKEN, token)
            accountToken = token
            this@AppModel.token = token
            loadServers()
        }
    }

    fun cancelSignIn() {
        pinPoll?.cancel()
        linkCode = null
        authURL = null
        show(Phase.SIGNED_OUT)
    }

    fun signOut() {
        pinPoll?.cancel()
        session++
        closePlayer()
        secrets.delete(TOKEN)
        clearProfile()
        token = null
        accountToken = null
        user = null
        servers = emptyList()
        profiles = emptyList()
        show(Phase.SIGNED_OUT)
    }

    // Servers

    /** Counts sign-ins and profile switches: what was still being looked up for an earlier one is left alone. */
    private var session = 0

    /** Finds the account's servers and connects to all at once. Opens as soon as the first answers. */
    suspend fun loadServers() {
        val token = token ?: return show(Phase.SIGNED_OUT)
        val now = ++session
        show(Phase.LOADING, "Finding your Plex servers…")
        val resources = try {
            val account = scope.async { runCatching { PlexTV.user(token) }.getOrNull() }
            val found = PlexTV.resources(token).filter { it.isServer }
            val someone = account.await()
            if (now != session) return
            user = someone
            found
        } catch (e: PlexException) {
            if (now != session) return
            if (e.status == 401 || e.status == 422) {
                if (activeProfileUUID == null) return signOut()
                clearProfile()
                this.token = accountToken
                return loadServers()
            }
            return show(Phase.FAILED, "Couldn't reach plex.tv. ${e.message}")
        }
        scope.launch {
            val found = accountToken?.let { runCatching { PlexTV.homeUsers(it) }.getOrNull() }.orEmpty()
            if (now == session) profiles = found
        }

        if (resources.isEmpty()) return show(Phase.FAILED, "No Plex Media Servers are linked to this account.")
        servers = resources.sortedWith(compareBy({ !it.owned }, { it.name.lowercase() })).map(::ServerState)
        show(Phase.LOADING, if (servers.size == 1) "Connecting to ${servers[0].name}…" else "Connecting to your ${servers.size} servers…")

        val saved = runCatching { JSONObject(Prefs.string(SERVER_URIS)) }.getOrDefault(JSONObject())
        servers.map { state ->
            scope.launch {
                connect(state, token, saved.optString(state.id))
                state.connection?.takeIf { now == session }?.let {
                    saved.put(state.id, it.baseURL)
                    if (phase == Phase.LOADING) show(Phase.READY)
                    refresh()
                }
            }
        }.joinAll()
        if (now != session) return
        Prefs.set(SERVER_URIS, saved.toString())
        if (connectedServers.isEmpty() && phase == Phase.LOADING) {
            show(Phase.FAILED, "Couldn't reach ${servers.joinToString(" and ") { it.name }}. ${servers.firstOrNull()?.error.orEmpty()}")
        }
    }

    private suspend fun connect(state: ServerState, token: String, preferred: String?) {
        state.isConnecting = true
        state.error = null
        try {
            val connection = PlexConnector.connect(state.resource, token, preferred)
            state.libraries = connection.libraries().filter { it.isVideo }
            state.connection = connection
        } catch (e: PlexException) {
            state.connection = null
            state.libraries = emptyList()
            state.error = e.message
        } finally {
            state.isConnecting = false
        }
    }

    /** Tries a server that didn't answer again. */
    suspend fun reconnect(id: String) {
        val token = token ?: return
        val state = servers.firstOrNull { it.id == id } ?: return
        connect(state, token, null)
        if (state.isOnline && phase == Phase.FAILED) show(Phase.READY)
        refresh()
    }

    /** The server, if it answers now. Looks for it again when it doesn't: its address can have changed. */
    suspend fun freshServer(id: String): PlexServer? {
        serverById(id)?.let { if (it.isReachable()) return it }
        reconnect(id)
        return serverById(id)
    }

    /** Back in the app after a while: the network can be another one, and takes a moment to come back after sleep. */
    fun cameBack() = scope.launch {
        if (phase != Phase.READY) return@launch
        for (wait in listOf(0L, 3, 5, 10, 20)) {
            delay(wait * 1000)
            if (token == null || servers.toList().gather { freshServer(it.id) != null }.all { it }) return@launch
        }
    }

    // Plex Home profiles

    /** The profile in use: the one switched to, else the account's own. */
    val activeProfile get() = profiles.firstOrNull { it.uuid == activeProfileUUID } ?: profiles.firstOrNull { it.isAdmin }

    /** Switches profile. Throws with a readable message when a PIN is missing or wrong. */
    suspend fun switchProfile(profile: PlexHomeUser, pin: String?) {
        val accountToken = accountToken ?: return
        val profileToken = PlexTV.switchHomeUser(profile, pin, accountToken)
        closePlayer()
        if (profile.isAdmin) {
            clearProfile()
        } else {
            secrets.write(PROFILE_TOKEN, profileToken)
            Prefs.set(ACTIVE_PROFILE, profile.uuid)
        }
        activeProfileUUID = profile.uuid
        token = if (profile.isAdmin) accountToken else profileToken
        servers = emptyList()
        scope.launch { loadServers() }
    }

    private fun clearProfile() {
        secrets.delete(PROFILE_TOKEN)
        Prefs.remove(ACTIVE_PROFILE)
        activeProfileUUID = null
    }

    // Library actions

    fun refresh() {
        refreshID++
    }

    /** Runs a change on a server, then says how it went. */
    suspend fun attempt(success: String? = null, work: suspend () -> Unit): Boolean = try {
        work()
        success?.let(::notice)
        true
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        notice(e.message ?: "That didn't work.")
        false
    }

    fun setWatched(item: PlexItem, watched: Boolean) = scope.launch {
        attempt { serverFor(item)?.setWatched(item.ratingKey, watched) }
        refresh()
    }

    /** For a show or season, the episode Play should start: the one in progress, else the first unwatched. */
    private suspend fun episodeToPlay(item: PlexItem): PlexItem? {
        val server = serverFor(item) ?: return null
        val episodes = if (item.type == "season") server.children(item.ratingKey) else server.allLeaves(item.ratingKey)
        return episodes.firstOrNull { it.progress != null } ?: episodes.firstOrNull { !it.isWatched } ?: episodes.firstOrNull()
    }

    /** What Play means for any item: a video itself, a show's next episode, a playlist's first item. */
    private suspend fun requestFor(item: PlexItem, isPrivate: Boolean): PlayRequest? = when {
        item.isPlayable -> PlayRequest(item, isPrivate)
        item.isContainer -> episodeToPlay(item)?.let { PlayRequest(it, isPrivate) }
        item.isPlaylist -> serverFor(item)?.playlistItems(item.ratingKey)?.firstOrNull { it.isPlayable }
            ?.let { PlayRequest(it, isPrivate).copy(playlistKey = item.ratingKey) }
        else -> null
    }

    // Playing

    fun play(item: PlexItem, isPrivate: Boolean = false) = scope.launch {
        attempt { requestFor(item, isPrivate)?.let(::play) ?: notice("There's nothing to play here yet.") }
    }

    /** Opens the player. A new request replaces what's playing. */
    fun play(request: PlayRequest) {
        player?.close()
        val pending = pendingSleep?.takeIf { System.currentTimeMillis() - it.second < 120_000 }?.first
        pendingSleep = null
        player = newPlayer(this).also { it.load(if (request.sleep == null) request.copy(sleep = pending) else request) }
    }

    fun closePlayer() {
        player?.close() ?: return
        player = null
        // Waits a moment so the server has saved the final position.
        scope.launch {
            delay(1500)
            refresh()
        }
    }

    /**
     * Plays from the last moment you were awake. Unless you said they count, the videos you slept through go back to
     * unwatched first.
     */
    fun resumeDoze(record: DozeRecord) = scope.launch {
        if (record.needsAnswer) SleepJournal.keepUnwatched(record, ::serverById)
        SleepJournal.update(record.id) { it.copy(answered = true, bannerDismissed = true) }
        play(PlayRequest(record.item.ratingKey, record.item.serverID, startAt = record.position))
    }

    // Links

    /** Waits, while starting up, until a server is connected. False when that won't happen. */
    private suspend fun waitUntilReady(): Boolean {
        repeat(120) {
            when (phase) {
                Phase.READY -> return true
                Phase.STARTING, Phase.LOADING -> delay(250)
                else -> return false
            }
        }
        return false
    }

    /** What a link means: a show's next episode, or the best-matching title. */
    private suspend fun find(text: String, showsOnly: Boolean): PlexItem? {
        val results = connectedServers.gather { it.search(text) }.flatten().filter { !showsOnly || it.type == "show" }
        val pick = results.firstOrNull { it.title.equals(text, ignoreCase = true) } ?: results.firstOrNull() ?: return null
        return if (pick.isContainer) runCatching { episodeToPlay(pick) }.getOrNull() else pick
    }

    /** Carries out a pillowcast:// link. */
    fun open(url: String) = scope.launch {
        val link = ShortcutLink.parse(url) ?: return@launch notice("Pillowcast doesn't understand the link “$url”.")
        when (link) {
            is ShortcutLink.Sleep -> player?.let {
                link.command.apply(it.sleepTimer)
                it.flash(link.command.confirmation)
            } ?: run { pendingSleep = link.command to System.currentTimeMillis() }
            ShortcutLink.Pause -> player?.pause()
            ShortcutLink.Resume -> player?.play()
            ShortcutLink.Toggle -> player?.togglePlayPause()
            is ShortcutLink.Mix -> when {
                SleepMix.shows.isEmpty() -> notice("Your Sleep Mix is empty. Pick a few comfort shows under Sleep Mix first.")
                !waitUntilReady() -> notReady()
                else -> play(PlayRequest.mix(link.minutes ?: Prefs.int(Prefs.MIX_MINUTES)))
            }
            is ShortcutLink.Play -> {
                if (!waitUntilReady()) return@launch notReady()
                val item = find(link.query, link.showsOnly) ?: return@launch notice("Couldn't find “${link.query}” on your Plex servers.")
                play(PlayRequest(item, link.isPrivate).copy(sleep = link.sleep))
            }
        }
    }

    private fun notReady() = notice("Pillowcast isn't connected to Plex yet. Sign in, then try the link again.")

    private companion object {
        const val TOKEN = "plex-user-token"
        const val PROFILE_TOKEN = "plex-profile-token"
        const val ACTIVE_PROFILE = "activeProfileUUID"
        const val SERVER_URIS = "serverURIs"
    }
}
