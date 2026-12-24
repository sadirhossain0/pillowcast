package app.pillowcast.pillowcast.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material.icons.outlined.MovieFilter
import androidx.compose.material.icons.rounded.Bed
import androidx.compose.material.icons.rounded.Bedtime
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.DoneAll
import androidx.compose.material.icons.rounded.NightsStay
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.WifiOff
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.pillowcast.pillowcast.AppModel
import app.pillowcast.pillowcast.ServerState
import app.pillowcast.pillowcast.core.DozeRecord
import app.pillowcast.pillowcast.core.GoToSleep
import app.pillowcast.pillowcast.core.PlexHub
import app.pillowcast.pillowcast.core.PlexItem
import app.pillowcast.pillowcast.core.Prefs
import app.pillowcast.pillowcast.core.SleepJournal
import app.pillowcast.pillowcast.core.SleepMix
import app.pillowcast.pillowcast.core.SleepStats
import app.pillowcast.pillowcast.core.formatTime
import app.pillowcast.pillowcast.core.gather
import kotlinx.coroutines.launch

/** Continue Watching from every server, then each server's own rows. */
class HomeData {
    var continueWatching by mutableStateOf(emptyList<PlexItem>())
    var hubs by mutableStateOf(emptyList<PlexHub>())

    /** What you've played most, for the Top 10 look. */
    var topTen by mutableStateOf(emptyList<PlexItem>())
    var loading by mutableStateOf(true)

    suspend fun load(app: AppModel) {
        val answers = app.connectedServers.gather { it.homeHubs() }
        // Nobody answered, such as just after waking up: what's here is better than an empty page.
        if (answers.isEmpty() && !loading) return
        val all = answers.flatten()
        continueWatching = all.filter { it.isContinueWatching }.flatMap { it.items }.distinctBy { it.id }.sortedByDescending { it.lastViewedAt ?: 0 }
        hubs = all.filter { !it.isContinueWatching && it.items.isNotEmpty() }
        loading = false
    }

    suspend fun loadTopTen(app: AppModel) {
        topTen = app.servers.flatMap { s -> s.libraries.mapNotNull { library -> s.connection?.to(library) } }
            .gather { (server, library) -> server.mostPlayed(library.key) }.flatten().sortedByDescending { it.viewCount ?: 0 }.take(10)
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun HomeScreen() {
    val ui = LocalUi.current
    val app = ui.app
    val data = kept { HomeData() }
    val look = Look.current
    val servers = app.connectedServers.map { it.machineID }
    LaunchedEffect(app.refreshID, servers) { data.load(app) }
    LaunchedEffect(app.refreshID, servers, look) { if (look == Look.TOP_TEN) data.loadTopTen(app) }
    if (data.loading) return Box(Modifier.fillMaxSize(), Alignment.Center) { StatusMessage("Loading your shows…", loading = true) }

    val pad = pagePadding
    val wide = isWide
    // The Sidebar look starts with what you were watching; the others with a big picture.
    val feature = if (look == Look.SIDEBAR) null else data.continueWatching.firstOrNull() ?: data.hubs.flatMap { it.items }.firstOrNull { it.art != null }
    // Ember shows what's new as a wall of posters instead of rows.
    val wall = if (look == Look.EMBER) data.hubs.filter { it.isRecent }.flatMap { it.items }.distinctBy { it.id } else emptyList()
    val rows = if (look == Look.EMBER) data.hubs.filter { !it.isRecent } else data.hubs
    val plan = GoToSleep.plan(data.continueWatching, SleepMix.shows.size, Prefs.int(Prefs.GO_TO_SLEEP_MINUTES), Prefs.bool(Prefs.GO_TO_SLEEP_DIMS))
    val insets = WindowInsets.safeDrawing.asPaddingValues()
    val scope = rememberCoroutineScope()
    var pulled by remember { mutableStateOf(false) }

    @Composable
    fun ContinueShelf() = Shelf("Continue Watching") {
        itemsIndexed(data.continueWatching, key = { _, item -> item.id }) { i, item ->
            LandscapeCard(item, "continue/${item.id}", first = i == 0 && feature == null, onLongClick = { ui.open(item) }) { app.play(item) }
        }
    }

    PullToRefreshBox(pulled, {
        scope.launch {
            pulled = true
            data.load(app)
            pulled = false
        }
    }) {
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = insets.calculateBottomPadding() + 48.dp)) {
            if (look == Look.TOP_TEN && feature != null) {
                item("banner") { Banner(feature) }
            } else {
                item("top") { Box(Modifier.height(insets.calculateTopPadding())) }
            }
            if (look == Look.SIDEBAR && wide) item("search") { SearchBox { ui.goTo(Page.Search) } }
            if (look == Look.EMBER && feature != null) item("banner") { SplitBanner(feature) }
            if (app.offlineServers.isNotEmpty() && app.connectedServers.isNotEmpty()) item("offline") { OfflineNotice(app.offlineServers) }
            SleepJournal.bannerRecord?.let { item("doze") { Box(Modifier.padding(pad, 20.dp, pad, 0.dp)) { DozeCard(it) } } }
            if (look == Look.SIDEBAR && data.continueWatching.isNotEmpty()) item("continue") { ContinueShelf() }
            if (plan != null) item("sleep") { GoToSleepCard(plan) }
            if (look == Look.TOP_TEN && data.topTen.size >= 3) {
                item("top ten") {
                    Shelf("Your Top ${data.topTen.size}") { itemsIndexed(data.topTen, key = { _, item -> item.id }) { i, item -> RankedPoster(i + 1, item) } }
                }
            }
            if (look != Look.SIDEBAR && data.continueWatching.isNotEmpty()) item("continue") { ContinueShelf() }
            if (wall.isNotEmpty()) item("wall") { PosterWall(wall) }
            itemsIndexed(rows, key = { i, hub -> "$i/${hub.serverID}/${hub.identifier}" }) { _, hub ->
                Shelf(if (app.hasSeveralServers) "${hub.title}  ·  ${hub.serverName}" else hub.title) {
                    itemsIndexed(hub.items) { _, item ->
                        val key = "${hub.serverID}/${hub.identifier}/${item.id}"
                        if (item.type == "episode" || item.type == "clip") LandscapeCard(item, key) { ui.open(item) } else PosterCard(item, focusKey = key)
                    }
                }
            }
            if (data.continueWatching.isEmpty() && data.hubs.isEmpty()) {
                item("empty") { StatusMessage("Nothing here yet. Add some movies or shows to your Plex server.", Icons.Outlined.MovieFilter) }
            }
        }
    }
}

/** Looks like a search field; opens Search. */
@Composable
private fun SearchBox(onClick: () -> Unit) = FocusCard(onClick, Modifier.padding(pagePadding, 22.dp, pagePadding, 0.dp).fillMaxWidth(), shape = RoundedCornerShape(10.dp)) {
    Row(Modifier.fillMaxWidth().background(Look.current.surface).padding(16.dp, 13.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
        Icon(Icons.Rounded.Search, null, Modifier.size(21.dp), Subtle)
        Text("Search your library", color = Subtle, fontSize = 15.sp)
    }
}

/** A poster with its place beside it, partly behind. */
@Composable
private fun RankedPoster(rank: Int, item: PlexItem) = Box(Modifier.width(if (rank >= 10) 262.dp else 206.dp)) {
    val density = androidx.compose.ui.platform.LocalDensity.current
    Text(
        "$rank",
        Modifier.offset(y = (-6).dp).clearAndSetSemantics { contentDescription = "Number $rank" },
        // In dp, so large system text doesn't push it over the poster.
        style = TextStyle(
            color = Color(0xFF8D8F99),
            fontFamily = Bebas,
            fontSize = with(density) { 220.dp.toSp() },
            letterSpacing = with(density) { (if (rank >= 10) -10 else 0).dp.toSp() },
            drawStyle = Stroke(with(density) { 3.dp.toPx() }),
        ),
    )
    PosterCard(item, Modifier.align(Alignment.TopEnd).width(134.dp), focusKey = "top/${item.id}")
}

@Composable
private fun PosterWall(items: List<PlexItem>) = Column(Modifier.padding(pagePadding, 26.dp, pagePadding, 0.dp)) {
    ShelfTitle("Recently Added", Modifier.padding(bottom = 12.dp))
    BoxWithConstraints {
        val columns = (maxWidth / 168.dp).toInt().coerceAtLeast(3)
        Column(verticalArrangement = Arrangement.spacedBy(18.dp)) {
            for (row in items.take(columns * 4).chunked(columns)) {
                Row(horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                    for (item in row) PosterCard(item, Modifier.weight(1f), focusKey = "wall/${item.id}")
                    repeat(columns - row.size) { Box(Modifier.weight(1f)) }
                }
            }
        }
    }
}

/** A large backdrop for what you were last watching, with Play and More Info. */
@Composable
private fun Banner(item: PlexItem) {
    val app = LocalUi.current.app
    val background = Look.current.background
    val height = (LocalConfiguration.current.screenHeightDp * 0.62f).coerceIn(330f, 600f).dp
    Box(Modifier.fillMaxWidth().height(height)) {
        NetImage(app.serverFor(item)?.imageURL(item.backdropPath ?: item.landscapePath, 1920, 1080), Modifier.fillMaxSize())
        Box(
            Modifier.fillMaxSize().background(
                Brush.verticalGradient(0f to background.copy(alpha = 0.35f), 0.35f to Color.Transparent, 0.85f to background.copy(alpha = 0.93f), 1f to background),
            ).background(Brush.horizontalGradient(0f to background.copy(alpha = 0.8f), 0.6f to Color.Transparent)),
        )
        Box(Modifier.align(Alignment.BottomStart).padding(pagePadding, 20.dp)) { BannerDetails(item, small = screenWidth < 600) }
    }
}

/** Ember's first card: words on one side, the picture on the other. */
@Composable
private fun SplitBanner(item: PlexItem) = Box(Modifier.padding(pagePadding, 14.dp, pagePadding, 0.dp).clip(RoundedCornerShape(26.dp)).background(Look.current.surface)) {
    val url = LocalUi.current.app.serverFor(item)?.imageURL(item.backdropPath ?: item.landscapePath, 1280, 720)
    if (screenWidth < 700) {
        Column {
            NetImage(url, Modifier.fillMaxWidth().height(180.dp))
            Box(Modifier.padding(20.dp)) { BannerDetails(item, small = true) }
        }
    } else {
        Row(Modifier.height(IntrinsicSize.Min).heightIn(min = 270.dp)) {
            Box(Modifier.weight(2f).fillMaxHeight().padding(32.dp), Alignment.CenterStart) { BannerDetails(item, small = screenWidth < 1100) }
            NetImage(url, Modifier.weight(3f).fillMaxHeight())
        }
    }
}

/** The featured title, where you are in it, and its buttons. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun BannerDetails(item: PlexItem, small: Boolean) {
    val ui = LocalUi.current
    Column {
        Text(
            item.cardTitle,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
            style = if (Look.current == Look.TOP_TEN) {
                TextStyle(fontFamily = Bebas, fontSize = if (small) 56.sp else 84.sp, lineHeight = if (small) 54.sp else 80.sp)
            } else {
                TextStyle(fontSize = if (small) 30.sp else 42.sp, lineHeight = if (small) 34.sp else 46.sp, fontWeight = Heavy, letterSpacing = (-0.6).sp)
            },
        )
        if (item.type == "episode") Text(item.cardSubtitle, Modifier.padding(top = 6.dp), Color(0xCCFFFFFF), fontSize = 16.sp)
        item.progress?.let {
            ProgressLine(it, Modifier.padding(top = 12.dp).width(220.dp).clip(RoundedCornerShape(2.dp)))
            Text(item.remainingText.orEmpty(), Modifier.padding(top = 5.dp), Color(0xCCFFFFFF), style = Small)
        }
        FlowRow(Modifier.padding(top = 18.dp), Arrangement.spacedBy(12.dp), Arrangement.spacedBy(12.dp)) {
            PrimaryButton(if (item.progress != null) "Resume" else "Play", Icons.Rounded.PlayArrow, Modifier.autofocus("banner", first = true)) { ui.app.play(item) }
            SecondaryButton("More Info", Icons.Outlined.Info, Modifier.autofocus("banner info")) { ui.open(item) }
        }
    }
}

fun offlineHeadline(names: List<String>): String {
    val list = if (names.size <= 2) names.joinToString(" and ") else "${names.size} of your servers"
    return if (names.size == 1) "$list is offline, so its shows aren't here." else "$list are offline, so their shows aren't here."
}

/** "Living Room is offline, so its shows aren't here." With a way to try again. */
@Composable
private fun OfflineNotice(servers: List<ServerState>) {
    val app = LocalUi.current.app
    val shape = RoundedCornerShape(14.dp)
    Row(
        Modifier.padding(pagePadding, 20.dp, pagePadding, 0.dp).fillMaxWidth().background(Offline.copy(alpha = 0.1f), shape)
            .border(1.dp, Offline.copy(alpha = 0.25f), shape).padding(14.dp, 10.dp),
        Arrangement.spacedBy(12.dp),
        Alignment.CenterVertically,
    ) {
        Icon(Icons.Rounded.WifiOff, null, tint = Offline)
        Column(Modifier.weight(1f)) {
            Text(offlineHeadline(servers.map { it.name }), fontWeight = FontWeight.SemiBold)
            Text("Check that the server's computer is awake and Plex Media Server is running.", color = Subtle, style = Small)
        }
        TextButton({ app.scope.launch { servers.gather { app.reconnect(it.id) } } }) { Text("Try Again") }
    }
}

/** Start bedtime in one tap. */
@Composable
private fun GoToSleepCard(plan: GoToSleep) {
    val app = LocalUi.current.app
    val sentence = SleepStats.sentence
    val suggested = SleepStats.suggestedTimer?.takeIf { it != plan.minutes }
    val narrow = screenWidth < 600

    @Composable
    fun Words(modifier: Modifier) = Column(modifier) {
        Text("Ready for bed?", fontSize = 16.sp, fontWeight = Bold)
        Text(plan.summary, color = Subtle, style = Small.copy(fontSize = 14.sp))
        if (sentence != null) {
            Text(if (suggested != null) "$sentence A $suggested-minute timer would cover most nights." else sentence, Modifier.padding(top = 6.dp), Subtle, style = Small)
            if (suggested != null) TextButton({ Prefs.set(Prefs.GO_TO_SLEEP_MINUTES, suggested) }) { Text("Use $suggested minutes") }
        }
    }

    @Composable
    fun Go() = PrimaryButton("Go to Sleep", Icons.Rounded.Bedtime, Modifier.autofocus("go to sleep")) { app.play(plan.request) }

    val box = Modifier.padding(pagePadding, 24.dp, pagePadding, 0.dp).fillMaxWidth().background(Card, RoundedCornerShape(16.dp)).padding(16.dp, 14.dp)
    if (narrow) {
        Column(box, Arrangement.spacedBy(12.dp)) {
            Words(Modifier)
            Go()
        }
    } else {
        Row(box, Arrangement.spacedBy(14.dp), Alignment.CenterVertically) {
            Icon(Icons.Rounded.Bed, null, Modifier.size(28.dp), Look.current.accent)
            Words(Modifier.weight(1f))
            Go()
        }
    }
}

/** "You dozed off here": resume from the last moment you were awake. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun DozeCard(record: DozeRecord) {
    val app = LocalUi.current.app
    val look = Look.current
    val shape = RoundedCornerShape(16.dp)
    val what = listOfNotNull(record.item.title, record.item.code).joinToString(" · ")
    val slept = if (record.needsAnswer) " ${record.sleptSummary.replaceFirstChar { it.uppercase() }} played while you slept." else ""
    Row(
        Modifier.fillMaxWidth().background(Brush.linearGradient(listOf(look.deep.copy(alpha = 0.35f), look.glow.copy(alpha = 0.12f))), shape)
            .border(1.dp, look.accent.copy(alpha = 0.35f), shape).padding(16.dp),
        Arrangement.spacedBy(14.dp),
    ) {
        Icon(Icons.Rounded.NightsStay, null, Modifier.size(30.dp), look.accent)
        Column(Modifier.weight(1f)) {
            Text("You dozed off ${record.whenText()}", fontSize = 16.sp, fontWeight = Bold)
            Text("$what, at ${formatTime(record.position)}.$slept", color = Subtle)
            FlowRow(Modifier.padding(top = 12.dp), Arrangement.spacedBy(8.dp), Arrangement.spacedBy(8.dp)) {
                PrimaryButton("Pick Up There", Icons.Rounded.PlayArrow) { app.resumeDoze(record) }
                if (record.needsAnswer) SecondaryButton("They Count", Icons.Rounded.DoneAll) { SleepJournal.update(record.id) { it.copy(answered = true) } }
            }
        }
        IconAction("Dismiss", Icons.Rounded.Close, size = 20.dp) { SleepJournal.update(record.id) { it.copy(bannerDismissed = true) } }
    }
}
