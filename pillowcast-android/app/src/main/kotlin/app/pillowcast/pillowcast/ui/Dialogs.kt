package app.pillowcast.pillowcast.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.DeleteOutline
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.QueryStats
import androidx.compose.material.icons.outlined.Sync
import androidx.compose.material.icons.rounded.Lock
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.pillowcast.pillowcast.core.GoToSleep
import app.pillowcast.pillowcast.core.PlexHomeUser
import app.pillowcast.pillowcast.core.PlexItem
import app.pillowcast.pillowcast.core.PlexServer
import app.pillowcast.pillowcast.core.Prefs
import app.pillowcast.pillowcast.core.SleepTimer
import app.pillowcast.pillowcast.core.Updater
import app.pillowcast.pillowcast.core.analyze
import app.pillowcast.pillowcast.core.canBeManaged
import app.pillowcast.pillowcast.core.delete
import app.pillowcast.pillowcast.core.deleteWarning
import app.pillowcast.pillowcast.core.edit
import app.pillowcast.pillowcast.core.plural
import app.pillowcast.pillowcast.core.refreshMetadata
import kotlinx.coroutines.launch

fun Ui.closeDialog() {
    dialog = null
}

/** Asks before something that can't be undone. The safe choice has the focus. */
fun Ui.confirm(title: String, text: String, action: String, danger: Boolean = true, onConfirm: () -> Unit) {
    dialog = {
        AlertDialog(
            ::closeDialog,
            title = { Text(title) },
            text = { Text(text, Modifier.verticalScroll(rememberScrollState())) },
            dismissButton = { TextButton(::closeDialog, Modifier.focusNow()) { Text("Cancel") } },
            confirmButton = {
                Button(
                    {
                        closeDialog()
                        onConfirm()
                    },
                    colors = if (danger) ButtonDefaults.buttonColors(Offline, Color.White) else ButtonDefaults.buttonColors(),
                ) { Text(action) }
            },
        )
    }
}

/** One line of text. */
fun Ui.askForText(title: String, value: String, action: String, pin: Boolean = false, onDone: (String) -> Unit) {
    dialog = {
        var text by remember { mutableStateOf(value) }
        val done = {
            closeDialog()
            onDone(text)
        }
        AlertDialog(
            ::closeDialog,
            title = { Text(title) },
            text = {
                OutlinedTextField(
                    text,
                    { text = if (pin) it.filter(Char::isDigit).take(4) else it },
                    Modifier.fillMaxWidth().focusNow(),
                    singleLine = true,
                    visualTransformation = if (pin) PasswordVisualTransformation() else androidx.compose.ui.text.input.VisualTransformation.None,
                    keyboardOptions = KeyboardOptions(keyboardType = if (pin) KeyboardType.NumberPassword else KeyboardType.Text, imeAction = ImeAction.Done),
                    keyboardActions = KeyboardActions { done() },
                )
            },
            dismissButton = { TextButton(::closeDialog) { Text("Cancel") } },
            confirmButton = { Button(done) { Text(action) } },
        )
    }
}

// Looking after what's on a server you own

/** Edit, refresh and delete, for an item on a server you own. [onDeleted] runs once it's gone. */
fun Ui.showManageItem(item: PlexItem, onDeleted: () -> Unit = {}) {
    val server = app.serverFor(item) ?: return
    if (!server.owned || !item.canBeManaged) return
    fun run(success: String, work: suspend () -> Unit) {
        closeDialog()
        app.scope.launch { app.attempt(success, work) }
    }
    dialog = {
        AlertDialog(
            ::closeDialog,
            title = { Text(item.cardTitle) },
            text = {
                Column {
                    ListRow("Edit Title and Summary", Modifier.focusNow(), icon = Icons.Outlined.Edit, onClick = { edit(item, server) })
                    if (!item.isPlaylist && !item.isCollection) {
                        ListRow("Refresh Metadata", icon = Icons.Outlined.Sync, onClick = {
                            run("Plex is getting fresh details for “${item.title}”. They'll show up in a moment.") { server.refreshMetadata(item.ratingKey) }
                        })
                        ListRow("Analyze", icon = Icons.Outlined.QueryStats, onClick = {
                            run("Plex is analyzing “${item.title}”.") { server.analyze(item.ratingKey) }
                        })
                    }
                    ListRow("Delete…", icon = Icons.Outlined.DeleteOutline, color = Offline, onClick = {
                        confirm("Delete “${item.cardTitle}”?", item.deleteWarning, "Delete") {
                            app.scope.launch {
                                if (app.attempt("“${item.cardTitle}” was deleted.") { server.delete(item) }) {
                                    onDeleted()
                                    app.refresh()
                                }
                            }
                        }
                    })
                }
            },
            confirmButton = { TextButton(::closeDialog) { Text("Close") } },
        )
    }
}

private fun Ui.edit(item: PlexItem, server: PlexServer) {
    dialog = {
        var title by remember { mutableStateOf(item.title) }
        var summary by remember { mutableStateOf(item.summary.orEmpty()) }
        var saving by remember { mutableStateOf(false) }
        var error by remember { mutableStateOf<String?>(null) }
        AlertDialog(
            ::closeDialog,
            title = { Text("Edit “${item.title}”") },
            text = {
                Column(Modifier.verticalScroll(rememberScrollState()), Arrangement.spacedBy(12.dp)) {
                    OutlinedTextField(title, { title = it }, Modifier.fillMaxWidth().focusNow(), label = { Text("Title") }, singleLine = true)
                    OutlinedTextField(summary, { summary = it }, Modifier.fillMaxWidth(), label = { Text("Summary") }, minLines = 3, maxLines = 7)
                    Text(
                        if (item.isPlaylist) "Everyone who can see this playlist sees the change."
                        else "This changes what Plex shows, for everyone who uses the server. The file on disk keeps its name.",
                        color = Subtle,
                        style = Small,
                    )
                    error?.let { Text(it, color = Offline) }
                }
            },
            dismissButton = { TextButton(::closeDialog) { Text("Cancel") } },
            confirmButton = {
                Button(
                    {
                        if (title.isBlank()) {
                            error = "It needs a title."
                        } else {
                            saving = true
                            error = null
                            app.scope.launch {
                                try {
                                    server.edit(item, title.trim(), summary)
                                    closeDialog()
                                    app.refresh()
                                } catch (e: app.pillowcast.pillowcast.core.PlexException) {
                                    error = e.message
                                    saving = false
                                }
                            }
                        }
                    },
                    enabled = !saving,
                ) { Text("Save") }
            },
        )
    }
}

// Plex Home

/** Who's watching, with PINs for protected profiles. */
@OptIn(ExperimentalLayoutApi::class)
fun Ui.showProfiles() {
    dialog = {
        AlertDialog(
            ::closeDialog,
            title = { Text("Who's watching?") },
            text = {
                FlowRow(
                    Modifier.verticalScroll(rememberScrollState()).padding(6.dp),
                    Arrangement.spacedBy(20.dp),
                    Arrangement.spacedBy(20.dp),
                ) {
                    for (profile in app.profiles) {
                        val active = profile.uuid == app.activeProfile?.uuid
                        Column(Modifier.width(92.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                            FocusCard({ switchTo(profile) }, if (active) Modifier.focusNow() else Modifier, shape = CircleShape, label = profile.title) {
                                Box(Modifier.size(84.dp).background(if (active) Look.current.accent else Color.Transparent).padding(3.dp)) {
                                    NetImage(profile.thumb, Modifier.fillMaxSize().clip(CircleShape)) {
                                        Text(profile.title.take(1), Modifier.align(Alignment.Center), fontSize = 30.sp)
                                    }
                                }
                            }
                            Row(Modifier.padding(top = 8.dp), Arrangement.spacedBy(4.dp), Alignment.CenterVertically) {
                                if (profile.isProtected) Icon(Icons.Rounded.Lock, "Needs a PIN", Modifier.size(13.dp), Subtle)
                                Text(profile.title, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            }
                        }
                    }
                }
            },
            confirmButton = { TextButton(::closeDialog) { Text("Close") } },
        )
    }
}

private fun Ui.switchTo(profile: PlexHomeUser) {
    fun go(pin: String?) {
        app.scope.launch { if (app.attempt { app.switchProfile(profile, pin) }) goTo(Page.Home) }
    }
    closeDialog()
    if (profile.isProtected) askForText("PIN for ${profile.title}", "", "Switch", pin = true, onDone = ::go) else go(null)
}

// First night

/** Shown once after signing in: the few bedtime choices that matter most. All of them are in Settings too. */
fun Ui.showBedtimeSetup() {
    dialog = {
        AlertDialog(
            ::closeDialog,
            title = { Text("Set up bedtime") },
            text = {
                Column(Modifier.verticalScroll(rememberScrollState())) {
                    Text("You can change these any time in Settings.", color = Subtle)
                    ChoiceRow("Go to Sleep starts a sleep timer of", Prefs.int(Prefs.GO_TO_SLEEP_MINUTES), timerOptions) { Prefs.set(Prefs.GO_TO_SLEEP_MINUTES, it) }
                    PrefToggle("Start Go to Sleep with the screen dimmed", Prefs.GO_TO_SLEEP_DIMS)
                    PrefToggle("Fade the sound out as the timer runs out", Prefs.SLEEP_FADE)
                    if (Prefs.bool(Prefs.SLEEP_FADE)) {
                        ChoiceRow("Fade over the last", Prefs.int(Prefs.SLEEP_FADE_MINUTES), fadeOptions) { Prefs.set(Prefs.SLEEP_FADE_MINUTES, it) }
                    }
                    PrefToggle("Turn subtitles off when a sleep timer starts", Prefs.HIDE_SUBTITLES)
                    Text("Tip: add comfort shows to your Sleep Mix, and Go to Sleep plays them at random.", Modifier.padding(top = 8.dp), Subtle, style = Small)
                }
            },
            confirmButton = { Button(::closeDialog, Modifier.focusNow()) { Text("Done") } },
        )
    }
}

val timerOptions = GoToSleep.timerChoices.map { it to if (it == 0) "None" else "$it minutes" }
val fadeOptions = SleepTimer.fadeChoices.map { it to plural(it, "minute") }

@Composable
fun PrefToggle(title: String, key: String, subtitle: String? = null) = ToggleRow(title, Prefs.bool(key), subtitle = subtitle) { Prefs.set(key, it) }

/** The release's notes from GitHub. */
fun Ui.showReleaseNotes(version: String, notes: String) {
    dialog = {
        AlertDialog(
            ::closeDialog,
            title = { Text("What's new in $version") },
            text = {
                Column(Modifier.verticalScroll(rememberScrollState()), Arrangement.spacedBy(6.dp)) {
                    for ((line, heading) in Updater.noteLines(notes)) Text(line, fontWeight = if (heading) Bold else FontWeight.Normal)
                }
            },
            confirmButton = { TextButton(::closeDialog, Modifier.focusNow()) { Text("Close") } },
        )
    }
}
