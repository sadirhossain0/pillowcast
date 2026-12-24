package app.pillowcast.pillowcast.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.PlaylistPlay
import androidx.compose.material.icons.automirrored.rounded.Sort
import androidx.compose.material.icons.outlined.CollectionsBookmark
import androidx.compose.material.icons.outlined.Movie
import androidx.compose.material.icons.outlined.NightsStay
import androidx.compose.material.icons.rounded.Bedtime
import androidx.compose.material.icons.rounded.Block
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.CloudOff
import androidx.compose.material.icons.rounded.MoreHoriz
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.SearchOff
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.pillowcast.pillowcast.AppModel
import app.pillowcast.pillowcast.core.PlayRequest
import app.pillowcast.pillowcast.core.PlexException
import app.pillowcast.pillowcast.core.PlexItem
import app.pillowcast.pillowcast.core.PlexLibrary
import app.pillowcast.pillowcast.core.PlexRole
import app.pillowcast.pillowcast.core.Prefs
import app.pillowcast.pillowcast.core.SleepMix
import app.pillowcast.pillowcast.core.SleepTimer
import app.pillowcast.pillowcast.core.emptyTrash
import app.pillowcast.pillowcast.core.gather
import app.pillowcast.pillowcast.core.minutesText
import app.pillowcast.pillowcast.core.plural
import app.pillowcast.pillowcast.core.scan
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** Posters in a grid that fits the window, below a [header]. */
@Composable
fun PosterGrid(items: List<PlexItem>, onEnd: () -> Unit = {}, message: (@Composable () -> Unit)? = null, header: @Composable () -> Unit) {
    LazyVerticalGrid(
        GridCells.Adaptive(if (screenWidth < 600) 104.dp else 150.dp),
        Modifier.fillMaxSize(),
        contentPadding = PaddingValues(pagePadding, 20.dp, pagePadding, 40.dp),
        verticalArrangement = Arrangement.spacedBy(18.dp),
        horizontalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        item("header", { GridItemSpan(maxLineSpan) }) { header() }
        if (message != null) item("message", { GridItemSpan(maxLineSpan) }) { message() }
        itemsIndexed(items, key = { i, item -> "$i/${item.id}" }) { i, item ->
            if (i >= items.size - 12) LaunchedEffect(items.size) { onEnd() }
            PosterCard(item, Modifier.fillMaxWidth(), first = i == 0)
        }
    }
}

private val sorts = listOf(
    "titleSort" to "Title",
    "addedAt:desc" to "Recently Added",
    "originallyAvailableAt:desc" to "Release Date",
    "lastViewedAt:desc" to "Recently Watched",
    "audienceRating:desc" to "Rating",
)

/** One library: every title, or its collections. */
class LibraryData(private val library: PlexLibrary) {
    var sort by mutableStateOf("titleSort")
    var unwatched by mutableStateOf(false)
    var showCollections by mutableStateOf(false)
    var items by mutableStateOf(emptyList<PlexItem>())
    var collections by mutableStateOf<List<PlexItem>?>(null)
    var total by mutableIntStateOf(0)
    var loading by mutableStateOf(true)
    var error by mutableStateOf<String?>(null)
    var attempts by mutableIntStateOf(0)
    private var loadedAs: String? = null
    private var loadingMore = false

    /** Loads the first page, or again as much as is showing when only the contents may have changed. */
    suspend fun load(app: AppModel) {
        val key = "$sort|$unwatched"
        val again = key == loadedAs
        if (!again) {
            loading = true
            items = emptyList()
        }
        page(app, 0, if (again) items.size.coerceIn(90, 400) else 90) { items = it }
        if (error == null) loadedAs = key
    }

    suspend fun more(app: AppModel) {
        if (loading || loadingMore || items.size >= total) return
        loadingMore = true
        val key = loadedAs
        page(app, items.size, 90) { if (key == loadedAs) items = items + it }
        loadingMore = false
    }

    private suspend fun page(app: AppModel, start: Int, size: Int, use: (List<PlexItem>) -> Unit) {
        try {
            val server = app.serverById(library.serverID) ?: throw PlexException("The server this is on isn't connected.")
            val (found, count) = server.libraryItems(library.key, sort, unwatched, start, size)
            total = count
            error = null
            use(found)
            loading = false
        } catch (e: PlexException) {
            error = e.message
            loading = false
        }
    }

    suspend fun loadCollections(app: AppModel) {
        collections = runCatching { app.serverById(library.serverID)?.collections(library.key) }.getOrNull() ?: collections.orEmpty()
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun LibraryScreen(library: PlexLibrary) {
    val app = LocalUi.current.app
    val data = kept { LibraryData(library) }
    LaunchedEffect(app.refreshID, data.sort, data.unwatched, data.attempts) { data.load(app) }
    LaunchedEffect(app.refreshID, data.showCollections) { if (data.showCollections) data.loadCollections(app) }
    val collections = data.collections
    PosterGrid(
        items = if (data.showCollections) collections.orEmpty() else data.items,
        onEnd = { if (!data.showCollections) app.scope.launch { data.more(app) } },
        message = when {
            data.showCollections && collections == null || !data.showCollections && data.loading -> { { StatusMessage("Loading…", loading = true) } }
            data.showCollections && collections!!.isEmpty() -> { { StatusMessage("No collections in this library.", Icons.Outlined.CollectionsBookmark) } }
            data.showCollections -> null
            data.error != null && data.items.isEmpty() -> { { StatusMessage(data.error!!, Icons.Rounded.CloudOff, action = "Try Again") { data.attempts++ } } }
            data.items.isEmpty() -> { { StatusMessage(if (data.unwatched) "You've watched everything here." else "This library is empty.", Icons.Outlined.Movie) } }
            else -> null
        },
    ) {
        FlowRow(horizontalArrangement = Arrangement.spacedBy(10.dp), itemVerticalAlignment = Alignment.CenterVertically) {
            PageTitle(library.title)
            if (app.hasSeveralServers) Text(app.serverName(library.serverID).orEmpty(), color = Faint)
            FilterChip(!data.showCollections, { data.showCollections = false }, { Text("All") })
            FilterChip(data.showCollections, { data.showCollections = true }, { Text("Collections") })
            if (!data.showCollections) {
                Box {
                    var open by remember { mutableStateOf(false) }
                    FilterChip(false, { open = true }, { Text(sorts.first { it.first == data.sort }.second) }, leadingIcon = { Icon(Icons.AutoMirrored.Rounded.Sort, "Sort", Modifier.size(18.dp)) })
                    DropdownMenu(open, { open = false }) {
                        for ((key, title) in sorts) {
                            DropdownMenuItem({ Text(title) }, {
                                open = false
                                data.sort = key
                            }, trailingIcon = { if (key == data.sort) Icon(Icons.Rounded.Check, "Chosen") })
                        }
                    }
                }
                FilterChip(data.unwatched, { data.unwatched = !data.unwatched }, { Text("Unwatched") })
                if (data.total > 0) Text(plural(data.total, "title"), color = Faint)
            }
            ManageLibraryButton(library)
        }
    }
}

/** Scan, refresh and empty the trash, for a library on a server you own. */
@Composable
private fun ManageLibraryButton(library: PlexLibrary) {
    val ui = LocalUi.current
    val app = ui.app
    val server = app.serverById(library.serverID)?.takeIf { it.owned } ?: return
    var open by remember { mutableStateOf(false) }
    fun run(success: String, work: suspend () -> Unit) {
        open = false
        app.scope.launch { if (app.attempt(success, work)) app.refresh() }
    }
    Box {
        IconAction("Manage library", Icons.Rounded.MoreHoriz) { open = true }
        DropdownMenu(open, { open = false }) {
            DropdownMenuItem({ Text("Scan Library Files") }, { run("Plex is looking for new files in ${library.title}.") { server.scan(library.key) } })
            DropdownMenuItem({ Text("Refresh All Metadata") }, {
                run("Plex is getting fresh details for everything in ${library.title}. A big library can take a while.") { server.scan(library.key, everything = true) }
            })
            DropdownMenuItem({ Text("Empty Trash…") }, {
                open = false
                ui.confirm(
                    "Empty the trash in ${library.title}?",
                    "Plex forgets items whose files are missing. If a drive is only unplugged, connect it first.",
                    "Empty Trash",
                ) { run("The trash is empty.") { server.emptyTrash(library.key) } }
            })
        }
    }
}

/** Something a page loads once and shows as a grid. */
class ListData {
    var items by mutableStateOf<List<PlexItem>?>(null)

    /** Keeps what's showing when nothing answers. */
    suspend fun <A> load(from: List<A>, work: suspend (A) -> List<PlexItem>) {
        val answers = from.gather(work)
        if (answers.isNotEmpty() || items == null) items = answers.flatten()
    }
}

/** Video playlists from every server. */
@Composable
fun PlaylistsScreen() {
    val app = LocalUi.current.app
    val data = kept { ListData() }
    LaunchedEffect(app.refreshID) { data.load(app.connectedServers) { it.playlists() } }
    val found = data.items
    PosterGrid(
        found.orEmpty(),
        message = when {
            found == null -> { { StatusMessage("Loading…", loading = true) } }
            found.isEmpty() -> { { StatusMessage("No video playlists yet. Make one in Plex.", Icons.AutoMirrored.Rounded.PlaylistPlay) } }
            else -> null
        },
    ) { PageTitle("Playlists") }
}

/** Everything on a server with this actor in it. */
@Composable
fun PersonScreen(role: PlexRole, serverID: String) {
    val app = LocalUi.current.app
    val data = kept { ListData() }
    val server = app.serverById(serverID)
    LaunchedEffect(app.refreshID) {
        data.load(app.libraries.filter { it.serverID == serverID }) { server!!.itemsWithActor(it.key, role.tagID!!) }
        data.items = data.items?.sortedByDescending { it.year ?: 0 }
    }
    val found = data.items ?: return StatusMessage("Loading…", loading = true)
    PosterGrid(found) {
        Row(horizontalArrangement = Arrangement.spacedBy(20.dp), verticalAlignment = Alignment.CenterVertically) {
            NetImage(server?.imageURL(role.thumb, 240, 240), Modifier.size(96.dp).clip(CircleShape))
            Text(if (found.isEmpty()) "Nothing with ${role.name} in your libraries." else "${found.size} in your libraries", fontSize = 17.sp)
        }
    }
}

class SearchData {
    var text by mutableStateOf("")
    var results by mutableStateOf(emptyList<PlexItem>())
    var searched by mutableStateOf("")
    var searching by mutableStateOf(false)
}

/** Searches every connected server at once. */
@Composable
fun SearchScreen() {
    val app = LocalUi.current.app
    val data = kept { SearchData() }
    val field = remember { FocusRequester() }
    val keyboard = LocalSoftwareKeyboardController.current
    LaunchedEffect(Unit) { if (data.text.isEmpty()) runCatching { field.requestFocus() } }
    LaunchedEffect(data.text) {
        val text = data.text.trim()
        if (text == data.searched) return@LaunchedEffect
        delay(350)
        if (text.isNotEmpty()) {
            data.searching = true
            data.results = app.connectedServers.gather { it.search(text) }.flatten()
        } else {
            data.results = emptyList()
        }
        data.searching = false
        data.searched = text
    }
    PosterGrid(
        data.results,
        message = if (data.results.isEmpty() && data.searched.isNotEmpty() && !data.searching) {
            { StatusMessage("Nothing found for “${data.searched}”.", Icons.Rounded.SearchOff) }
        } else {
            null
        },
    ) {
        OutlinedTextField(
            data.text,
            { data.text = it },
            Modifier.fillMaxWidth().focusRequester(field),
            placeholder = { Text("Movies, shows and episodes") },
            leadingIcon = { Icon(Icons.Rounded.Search, null) },
            trailingIcon = {
                if (data.searching) CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                else if (data.text.isNotEmpty()) IconAction("Clear", Icons.Rounded.Close, size = 18.dp) { data.text = "" }
            },
            singleLine = true,
            shape = CircleShape,
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
            keyboardActions = KeyboardActions { keyboard?.hide() },
        )
    }
}

/** Comfort shows to fall asleep to: random episodes, played privately, with a sleep timer. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun SleepMixScreen() {
    val app = LocalUi.current.app
    val shows = SleepMix.shows
    LazyVerticalGrid(
        GridCells.Adaptive(if (screenWidth < 600) 104.dp else 150.dp),
        Modifier.fillMaxSize(),
        contentPadding = PaddingValues(pagePadding, 20.dp, pagePadding, 40.dp),
        verticalArrangement = Arrangement.spacedBy(18.dp),
        horizontalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        item("header", { GridItemSpan(maxLineSpan) }) {
            Column(Modifier.widthIn(max = 820.dp)) {
                PageTitle("Sleep Mix")
                Text(
                    "Random episodes from a few comfort shows, so you don't have to choose at bedtime. " +
                        "They play privately, so your watch history and Continue Watching stay as they are.",
                    Modifier.padding(top = 6.dp, bottom = 20.dp),
                    Subtle,
                )
                PrimaryButton("Start the Sleep Mix", Icons.Rounded.Bedtime, Modifier.autofocus("start", first = true), enabled = shows.isNotEmpty()) {
                    app.play(PlayRequest.mix(Prefs.int(Prefs.MIX_MINUTES)))
                }
                Column(Modifier.padding(top = 14.dp)) {
                    ChoiceRow("Sleep timer", Prefs.int(Prefs.MIX_MINUTES), listOf(0 to "None") + SleepTimer.presets.map { it to minutesText(it) }) { Prefs.set(Prefs.MIX_MINUTES, it) }
                    PrefToggle(
                        "Only episodes you've seen",
                        Prefs.MIX_WATCHED_ONLY,
                        "No spoilers, and nothing new to stay awake for. Shows you haven't watched yet play any episode.",
                    )
                    if (SleepMix.blocked.isNotEmpty()) {
                        ListRow("${plural(SleepMix.blocked.size, "episode")} left out", icon = Icons.Rounded.Block) {
                            TextButton(SleepMix::clearBlocked) { Text("Let them back in") }
                        }
                    }
                }
                if (shows.isEmpty()) {
                    StatusMessage("Your Sleep Mix is empty.\nOpen a show you like falling asleep to and choose “Add to Sleep Mix”.", Icons.Outlined.NightsStay)
                }
            }
        }
        itemsIndexed(shows, key = { _, show -> show.id }) { _, show ->
            Column {
                FocusCard({ SleepMix.remove(show) }, Modifier.fillMaxWidth().aspectRatio(2 / 3f), label = "Remove ${show.title}") {
                    NetImage(app.serverById(show.serverID)?.imageURL(show.thumb, 300, 450), Modifier.fillMaxSize())
                    Icon(
                        Icons.Rounded.Close,
                        null,
                        Modifier.align(Alignment.TopEnd).padding(6.dp).background(Color(0xAA000000), CircleShape).padding(5.dp).size(16.dp),
                    )
                }
                Text(show.title, Modifier.padding(top = 8.dp), fontSize = 14.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
    }
}
