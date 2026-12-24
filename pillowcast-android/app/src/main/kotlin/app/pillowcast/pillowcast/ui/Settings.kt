package app.pillowcast.pillowcast.ui

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.automirrored.rounded.Logout
import androidx.compose.material.icons.outlined.AccountCircle
import androidx.compose.material.icons.outlined.Dns
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.People
import androidx.compose.material.icons.rounded.CloudOff
import androidx.compose.material.icons.rounded.Insights
import androidx.compose.material.icons.rounded.Link
import androidx.compose.material.icons.rounded.Search
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.Button
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import app.pillowcast.pillowcast.core.PlexException
import app.pillowcast.pillowcast.core.PlexIdentity
import app.pillowcast.pillowcast.core.PlexServer
import app.pillowcast.pillowcast.core.PlexSession
import app.pillowcast.pillowcast.core.PlexSetting
import app.pillowcast.pillowcast.core.Prefs
import app.pillowcast.pillowcast.core.SleepStats
import app.pillowcast.pillowcast.core.SleepTimer
import app.pillowcast.pillowcast.core.SleptThroughMode
import app.pillowcast.pillowcast.core.StillWatching
import app.pillowcast.pillowcast.core.StreamQuality
import app.pillowcast.pillowcast.core.UpdatePhase
import app.pillowcast.pillowcast.core.changeSetting
import app.pillowcast.pillowcast.core.plural
import app.pillowcast.pillowcast.core.sessions
import app.pillowcast.pillowcast.core.settings
import app.pillowcast.pillowcast.core.stopSession
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

@Composable
fun SettingsScreen() {
    val ui = LocalUi.current
    val app = ui.app
    val updater = ui.updater
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(pagePadding, 20.dp, pagePadding, 48.dp)) {
        PageTitle("Settings")
        Section("Look") {
            ChoiceRow("Look", Look.current, Look.entries.map { it to it.title }, modifier = Modifier.autofocus("look", first = true)) { Prefs.set(Prefs.LOOK, it.key) }
        }
        Section("Account") {
            ListRow(
                app.user?.displayName ?: "Plex account",
                icon = Icons.Outlined.AccountCircle,
                subtitle = listOfNotNull(
                    app.activeProfile?.let { "Profile: ${it.title}" },
                    "${app.connectedServers.size} of ${plural(app.servers.size, "server")} connected",
                ).joinToString("  ·  "),
            )
            if (app.profiles.size > 1) ListRow("Switch Profile", icon = Icons.Outlined.People, onClick = { ui.showProfiles() })
            for (server in app.servers) {
                ListRow(
                    server.name,
                    subtitle = when {
                        server.isOnline -> if (server.connection!!.isLocal) "On your network" else "Remote"
                        else -> server.error ?: "Connecting…"
                    },
                ) {
                    if (!server.isOnline && !server.isConnecting) TextButton({ app.scope.launch { app.reconnect(server.id) } }) { Text("Retry") }
                    ServerDot(server)
                }
            }
            for (server in app.connectedServers.filter { it.owned }) {
                ListRow(
                    if (app.hasSeveralServers) "Server Settings: ${server.name}" else "Server Settings",
                    subtitle = "Everything the Plex server can be set to do, and what's playing on it",
                    icon = Icons.Outlined.Dns,
                    onClick = { ui.push(Page.ServerSettings(server)) },
                ) { Icon(Icons.AutoMirrored.Rounded.KeyboardArrowRight, null, tint = Subtle) }
            }
            ListRow("Sign Out", icon = Icons.AutoMirrored.Rounded.Logout, onClick = {
                ui.confirm("Sign out of Plex?", "You can sign in again at any time.", "Sign Out", danger = false) {
                    ui.goTo(Page.Home)
                    app.signOut()
                }
            })
        }
        Section("Playback") {
            ChoiceRow("Streaming quality", StreamQuality.current, StreamQuality.entries.map { it to it.title }) { Prefs.set(Prefs.QUALITY, it.key) }
            PrefToggle("Play the next episode automatically", Prefs.AUTOPLAY)
            PrefToggle("Skip intros automatically", Prefs.AUTO_SKIP_INTRO, "When your server has detected them (a Plex Pass feature).")
            PrefToggle(
                "Skip credits automatically",
                Prefs.AUTO_SKIP_CREDITS,
                "Credits music is often loud. Goes on to the next episode only when autoplay or a sleep timer would.",
            )
            if (!ui.isTV) {
                PrefToggle(
                    "Keep playing with the screen off",
                    Prefs.BACKGROUND_PLAYBACK,
                    "The sound carries on when you lock the phone or switch apps, with controls on the lock screen. It stops when the sleep timer ends.",
                )
                PrefToggle("Picture in picture when leaving the app", Prefs.AUTO_PIP, "Keeps the video playing in a small window.")
            }
            PrefToggle("Use the graphics chip for video", Prefs.HARDWARE_VIDEO, "Turn this off if videos stay black or never start. Applies to the next video.")
            ChoiceRow("Subtitle size", Prefs.int(Prefs.SUBTITLE_SIZE), listOf(75 to "Small", 100 to "Medium", 125 to "Large", 150 to "Larger", 200 to "Huge")) {
                Prefs.set(Prefs.SUBTITLE_SIZE, it)
            }
            ChoiceRow("Behind subtitles", Prefs.string(Prefs.SUBTITLE_BACKGROUND), listOf("shadow" to "A soft shadow", "box" to "A dark box", "none" to "Nothing")) {
                Prefs.set(Prefs.SUBTITLE_BACKGROUND, it)
            }
        }
        Section("Go to Sleep") {
            ChoiceRow("Sleep timer", Prefs.int(Prefs.GO_TO_SLEEP_MINUTES), timerOptions) { Prefs.set(Prefs.GO_TO_SLEEP_MINUTES, it) }
            PrefToggle(
                "Start with the screen dimmed",
                Prefs.GO_TO_SLEEP_DIMS,
                "The Go to Sleep button on Home plays your Sleep Mix, or what you were last watching if the mix is empty.",
            )
            val nights = SleepStats.nights.size
            ListRow(
                SleepStats.sentence ?: "Learning how long you take to fall asleep",
                icon = Icons.Rounded.Insights,
                subtitle = if (nights < SleepStats.ENOUGH) {
                    "After ${SleepStats.ENOUGH} nights that end with the sleep timer, Home suggests a timer length. $nights so far. Kept on this device only."
                } else {
                    "From your last ${nights.coerceAtMost(30)} nights that ended with the sleep timer. Kept on this device only."
                },
            ) { if (nights > 0) TextButton(SleepStats::clear) { Text("Forget") } }
        }
        Section("Bedtime") {
            PrefToggle("Fade the sound out before the sleep timer ends", Prefs.SLEEP_FADE)
            ChoiceRow("Fade over the last", Prefs.int(Prefs.SLEEP_FADE_MINUTES), fadeOptions) { Prefs.set(Prefs.SLEEP_FADE_MINUTES, it) }
            PrefToggle("Turn subtitles off when a sleep timer starts", Prefs.HIDE_SUBTITLES)
            ChoiceRow("Ask “Still watching?”", StillWatching.minutes, StillWatching.choices.map { it to StillWatching.title(it) }) { Prefs.set(Prefs.STILL_WATCHING, it) }
            if (!ui.isTV) {
                PrefToggle(
                    "Shake for ${SleepTimer.SNOOZE} more minutes",
                    Prefs.SHAKE_TO_SNOOZE,
                    "While a sleep timer counts down, give the phone a good shake. It buzzes to confirm.",
                )
            }
            PrefToggle("Bedtime look", Prefs.BEDTIME_LOOK, "The picture slowly dims and warms as the sleep timer runs out.")
            ChoiceRow("Episodes that play while you sleep", SleptThroughMode.current, SleptThroughMode.entries.map { it to it.title }) { Prefs.set(Prefs.SLEPT_THROUGH, it.key) }
        }
        Section("Updates") {
            PrefToggle("Update automatically", Prefs.AUTO_UPDATE, "Downloads new versions in the background. Android asks before installing them.")
            ListRow("Version ${PlexIdentity.version}", subtitle = updater.status) {
                if (updater.phase == UpdatePhase.READY) Button(updater::install) { Text("Install") }
                else OutlinedButton({ app.scope.launch { updater.check() } }, enabled = !updater.busy) { Text("Check Now") }
            }
        }
        Section("Links") {
            ListRow(
                "pillowcast:// links",
                icon = Icons.Rounded.Link,
                subtitle = "Start Pillowcast from shortcuts, scripts or another app:\npillowcast://play?show=Friends&sleep=45\n" +
                    "pillowcast://sleep?minutes=30   ·   pillowcast://mix   ·   pillowcast://pause",
            )
        }
        Text("Pillowcast ${PlexIdentity.version}. Not made by or connected with Plex, Inc.", Modifier.padding(top = 24.dp), Faint, style = Small)
    }
}

class ServerData {
    var settings by mutableStateOf<List<PlexSetting>?>(null)
    var sessions by mutableStateOf(emptyList<PlexSession>())
    var error by mutableStateOf<String?>(null)
    var attempts by mutableIntStateOf(0)
}

/** What's playing on a server you own, and all of the server's own settings. */
@Composable
fun ServerSettingsScreen(server: PlexServer) {
    val ui = LocalUi.current
    val app = ui.app
    val data = kept { ServerData() }
    var search by rememberSaveable { mutableStateOf("") }
    var advanced by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(data.attempts) {
        try {
            data.error = null
            data.settings = server.settings()
        } catch (e: PlexException) {
            data.error = e.message
        }
    }
    LaunchedEffect(Unit) {
        while (true) {
            try {
                data.sessions = server.sessions()
            } catch (_: PlexException) {
            }
            delay(10_000)
        }
    }

    fun change(setting: PlexSetting, value: String) {
        if (!setting.accepts(value)) return app.notice("“${setting.title}” has to be a number.")
        app.scope.launch {
            if (app.attempt { server.changeSetting(setting.id, value) }) {
                data.settings = data.settings?.map { if (it.id == setting.id) it.copy(value = value) else it }
            }
        }
    }

    fun stop(session: PlexSession) {
        val id = session.sessionID ?: return app.notice("This player can't be stopped from here.")
        app.scope.launch {
            try {
                server.stopSession(id, "Stopped by the server's owner.")
                data.sessions -= session
            } catch (_: PlexException) {
                app.notice("Couldn't stop it. Stopping other players needs Plex Pass.")
            }
        }
    }

    val words = search.trim()
    val groups = data.settings.orEmpty().filter { if (words.isEmpty()) advanced || !it.advanced else it.matches(words) }.groupBy { it.groupTitle }
    val heading = Modifier.padding(16.dp, 26.dp, 16.dp, 4.dp)
    LazyColumn(Modifier.fillMaxSize().widthIn(max = 820.dp), contentPadding = PaddingValues(bottom = 48.dp)) {
        item("top") {
            Text("These belong to the Plex server itself, so a change affects everyone who uses it.", Modifier.padding(16.dp, 8.dp), Subtle)
            OutlinedTextField(
                search,
                { search = it },
                Modifier.fillMaxWidth().padding(horizontal = 16.dp),
                placeholder = { Text("Find a setting") },
                leadingIcon = { Icon(Icons.Rounded.Search, null) },
                singleLine = true,
            )
            ToggleRow("Show advanced settings", advanced, Modifier.autofocus("advanced", first = true)) { advanced = it }
        }
        if (words.isEmpty()) {
            item("playing") { SectionTitle("Playing Now", heading) }
            if (data.sessions.isEmpty()) item("nothing") { ListRow("Nothing is playing on this server.") }
            items(data.sessions) { session ->
                ListRow(session.title, subtitle = "${session.user} on ${session.player}${if (session.state == "paused") ", paused" else ""}") {
                    OutlinedButton({ stop(session) }) { Text("Stop") }
                }
            }
        }
        when {
            data.error != null -> item("error") { StatusMessage(data.error!!, Icons.Rounded.CloudOff, action = "Try Again") { data.attempts++ } }
            data.settings == null -> item("loading") { StatusMessage("Loading…", loading = true) }
            groups.isEmpty() -> item("none") { ListRow("No settings match.") }
        }
        for ((title, settings) in groups) {
            item("group/$title") { SectionTitle(title, heading) }
            items(settings, key = { "setting/${it.id}" }) { setting ->
                when {
                    setting.type == "bool" -> ToggleRow(setting.title, setting.isOn, subtitle = setting.summary) { change(setting, "$it") }
                    setting.options.isNotEmpty() -> ChoiceRow(setting.title, setting.value, setting.options, setting.summary) { change(setting, it) }
                    else -> ListRow(
                        setting.title,
                        subtitle = listOf(setting.summary, setting.value.ifEmpty { "Not set" }).filter { it.isNotEmpty() }.joinToString("\n"),
                        onClick = { ui.askForText(setting.title, setting.value, "Save") { if (it != setting.value) change(setting, it) } },
                    ) { Icon(Icons.Outlined.Edit, null, Modifier.size(18.dp), Subtle) }
                }
            }
        }
    }
}
