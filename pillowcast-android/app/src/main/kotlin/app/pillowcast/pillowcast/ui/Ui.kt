package app.pillowcast.pillowcast.ui

import androidx.compose.foundation.layout.Box
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import app.pillowcast.pillowcast.AppModel
import app.pillowcast.pillowcast.core.PlayRequest
import app.pillowcast.pillowcast.core.PlexItem
import app.pillowcast.pillowcast.core.PlexLibrary
import app.pillowcast.pillowcast.core.PlexRole
import app.pillowcast.pillowcast.core.PlexServer
import app.pillowcast.pillowcast.core.Updater

sealed class Page(val key: String, val title: String) {
    data object Home : Page("home", "Pillowcast")
    data object Search : Page("search", "Search")
    data object Mix : Page("mix", "Sleep Mix")
    data object Playlists : Page("playlists", "Playlists")
    data object Settings : Page("settings", "Settings")

    /** On a phone: every server's libraries, and playlists. */
    data object Libraries : Page("libraries", "Library")
    class Library(val library: PlexLibrary) : Page("library/${library.id}", library.title)
    class Detail(val item: PlexItem) : Page("detail/${item.id}", item.title)
    class Person(val role: PlexRole, val serverID: String) : Page("person/$serverID/${role.tagID}", role.name)
    class ServerSettings(val server: PlexServer) : Page("server/${server.machineID}", server.name)
}

/** A page that's open, with what it has loaded, so going back to it doesn't start over. */
class Entry(val page: Page) {
    val kept = mutableMapOf<String, Any>()

    /** On a TV: what had the focus, to give it back. */
    var focused: String? = null
}

/** Where you are in the app, and what's asked of you. */
class Ui(val app: AppModel, val updater: Updater, val isTV: Boolean) {
    /** The first is one of the main pages; the rest were opened from it. */
    val stack = mutableStateListOf(Entry(Page.Home))
    val current get() = stack.last()
    val root get() = stack.first().page
    var dialog by mutableStateOf<(@Composable () -> Unit)?>(null)

    fun goTo(page: Page) {
        if (root.key == page.key && stack.size == 1) return
        stack.clear()
        stack += Entry(page)
    }

    fun push(page: Page) {
        stack += Entry(page)
    }

    /** Back leads home before it leaves the app. */
    fun canGoBack() = stack.size > 1 || root != Page.Home
    fun back(wide: Boolean) {
        if (stack.size > 1) {
            stack.removeAt(stack.lastIndex)
        } else {
            goTo(if (!wide && (root is Page.Library || root == Page.Playlists)) Page.Libraries else Page.Home)
        }
    }

    /** Opens a movie, show, season, collection or playlist page; plays an extra straight away. */
    fun open(item: PlexItem) {
        if (item.type == "clip") app.play(PlayRequest(item).copy(resume = false)) else push(Page.Detail(item))
    }
}

val LocalUi = staticCompositionLocalOf<Ui> { error("No Ui") }
val LocalEntry = staticCompositionLocalOf { Entry(Page.Home) }

/** Something a page keeps for as long as it's open, even while another page covers it. */
@Composable
inline fun <reified T : Any> kept(key: String = T::class.java.name, crossinline make: () -> T): T {
    val entry = LocalEntry.current
    return remember(entry, key) { entry.kept.getOrPut(key) { make() } as T }
}

val screenWidth @Composable get() = LocalConfiguration.current.screenWidthDp
val isWide @Composable get() = LocalUi.current.isTV || screenWidth >= 900
val pagePadding: Dp @Composable get() = if (LocalUi.current.isTV) 48.dp else if (screenWidth < 600) 16.dp else 32.dp

/**
 * On a TV, takes the focus when it appears: [first] when the page is new, or whatever had it when you come back.
 */
fun Modifier.autofocus(key: String, first: Boolean = false): Modifier = composed {
    val entry = LocalEntry.current
    val ui = LocalUi.current
    val requester = remember { FocusRequester() }
    if (ui.isTV) {
        var isNew by remember { mutableStateOf(true) }
        // A page that appears behind a dialog can't take the focus until that closes.
        val inFront = ui.dialog == null
        LaunchedEffect(inFront) {
            if (inFront && (isNew && entry.focused == key || first && entry.focused == null)) {
                isNew = false
                withFrameNanos {}
                runCatching { requester.requestFocus() }
            }
        }
    }
    focusRequester(requester).onFocusChanged { if (it.isFocused) entry.focused = key }
}

/** Dialogs and the player: takes the focus as soon as it appears, on a TV. */
fun Modifier.focusNow(): Modifier = composed {
    val isTV = LocalUi.current.isTV
    val requester = remember { FocusRequester() }
    if (isTV) {
        LaunchedEffect(Unit) {
            withFrameNanos {}
            runCatching { requester.requestFocus() }
        }
    }
    focusRequester(requester)
}

@Composable
fun DialogHost() {
    Box { LocalUi.current.dialog?.invoke() }
}
