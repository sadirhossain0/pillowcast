package app.pillowcast.pillowcast.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.outlined.Bedtime
import androidx.compose.material.icons.outlined.Movie
import androidx.compose.material.icons.outlined.VisibilityOff
import androidx.compose.material.icons.rounded.Bedtime
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.CloudOff
import androidx.compose.material.icons.rounded.DoneAll
import androidx.compose.material.icons.rounded.MoreHoriz
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.PlayCircle
import androidx.compose.material.icons.rounded.RemoveDone
import androidx.compose.material.icons.rounded.Replay
import androidx.compose.material.icons.rounded.Shuffle
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.pillowcast.pillowcast.AppModel
import app.pillowcast.pillowcast.core.MixShow
import app.pillowcast.pillowcast.core.PlayRequest
import app.pillowcast.pillowcast.core.PlexException
import app.pillowcast.pillowcast.core.PlexItem
import app.pillowcast.pillowcast.core.PlexRole
import app.pillowcast.pillowcast.core.SleepJournal
import app.pillowcast.pillowcast.core.SleepMix
import app.pillowcast.pillowcast.core.canBeManaged
import app.pillowcast.pillowcast.core.plural

/** A movie, show, season, episode, collection or playlist, with what belongs to it. */
class DetailData(item: PlexItem) {
    var item by mutableStateOf(item)
    var children by mutableStateOf(emptyList<PlexItem>())
    var related by mutableStateOf(emptyList<PlexItem>())
    var extras by mutableStateOf(emptyList<PlexItem>())
    var loading by mutableStateOf(true)
    var error by mutableStateOf<String?>(null)
    var attempts by mutableIntStateOf(0)

    suspend fun load(app: AppModel) {
        try {
            val server = app.serverFor(item) ?: throw PlexException("The server this is on isn't connected.")
            val full = if (item.isCollection || item.isPlaylist) item else server.metadata(item.ratingKey)
            children = when (full.type) {
                "show", "season" -> server.children(full.ratingKey)
                "collection" -> server.items(full.key.ifEmpty { "/library/collections/${full.ratingKey}/children" })
                "playlist" -> server.playlistItems(full.ratingKey)
                else -> emptyList()
            }
            item = full
            error = null
            loading = false
            if (full.type == "movie" || full.type == "show") {
                related = quietly { server.related(full.ratingKey) }
                extras = quietly { server.extras(full.ratingKey) }
            }
        } catch (e: PlexException) {
            error = e.message
            loading = false
        }
    }

    private suspend fun quietly(work: suspend () -> List<PlexItem>) = try {
        work()
    } catch (_: PlexException) {
        emptyList()
    }
}

@Composable
fun DetailScreen(first: PlexItem) {
    val ui = LocalUi.current
    val app = ui.app
    val data = kept { DetailData(first) }
    LaunchedEffect(app.refreshID, data.attempts) { data.load(app) }
    val item = data.item
    val server = app.serverFor(item)
    val background = Look.current.background
    val pad = pagePadding
    val insets = WindowInsets.safeDrawing.asPaddingValues()

    Box(Modifier.fillMaxSize()) {
        Box(Modifier.fillMaxWidth().aspectRatio(16 / 9f)) {
            NetImage(server?.imageURL(item.backdropPath ?: item.posterPath, 1600, 900), Modifier.fillMaxSize())
            Box(Modifier.fillMaxSize().background(Brush.verticalGradient(listOf(background.copy(alpha = 0.55f), background))))
        }
        when {
            data.error != null -> Box(Modifier.fillMaxSize(), Alignment.Center) {
                StatusMessage(data.error!!, Icons.Rounded.CloudOff, action = "Try Again") {
                    data.loading = true
                    data.error = null
                    data.attempts++
                }
            }
            data.loading -> Box(Modifier.fillMaxSize(), Alignment.Center) { StatusMessage("Loading…", loading = true) }
            else -> LazyColumn(
                Modifier.fillMaxSize(),
                contentPadding = PaddingValues(top = insets.calculateTopPadding() + 64.dp, bottom = insets.calculateBottomPadding() + 48.dp),
            ) {
                item("header") { Header(data) }
                SleepJournal.recordFor(item)?.let { item("doze") { Box(Modifier.padding(pad, 20.dp, pad, 0.dp)) { DozeCard(it) } } }
                if (!item.summary.isNullOrEmpty()) {
                    item("summary") {
                        Text(item.summary, Modifier.padding(pad, 24.dp, pad, 0.dp).widthIn(max = 820.dp), Color(0xDDFFFFFF), fontSize = 15.sp, lineHeight = 22.sp)
                    }
                }
                if (item.type == "show" && data.children.isNotEmpty()) posters("Seasons", data.children)
                if (item.type == "season" || item.isPlaylist) {
                    item("list title") { ShelfTitle(if (item.isPlaylist) "In This Playlist" else "Episodes", Modifier.padding(pad, 28.dp, pad, 8.dp)) }
                    items(data.children) { EpisodeRow(it, inPlaylist = item.isPlaylist, playlistKey = item.ratingKey.takeIf { item.isPlaylist }) }
                }
                if (item.isCollection && data.children.isNotEmpty()) posters("In This Collection", data.children)
                if (item.roles.isNotEmpty()) item("cast") { Shelf("Cast") { items(item.roles.take(24)) { CastCard(it, item) } } }
                if (data.extras.isNotEmpty()) {
                    item("extras") {
                        Shelf("Trailers & Extras") { items(data.extras) { x -> LandscapeCard(x, "extra/${x.id}", 260.dp, x.extraLabel) { ui.open(x) } } }
                    }
                }
                if (data.related.isNotEmpty()) posters("More Like This", data.related)
                item("facts") { Facts(item) }
            }
        }
        IconAction("Back", Icons.AutoMirrored.Rounded.ArrowBack, Modifier.safeDrawingPadding().padding(8.dp)) { ui.back(true) }
    }
}

private fun androidx.compose.foundation.lazy.LazyListScope.posters(title: String, items: List<PlexItem>) =
    item(title) { Shelf(title) { items(items) { PosterCard(it, focusKey = "$title/${it.id}") } } }

@Composable
private fun Header(data: DetailData) {
    val app = LocalUi.current.app
    val item = data.item
    val server = app.serverFor(item)
    val episode = item.type == "episode"

    @Composable
    fun Picture(width: Int) = NetImage(
        if (episode) server?.imageURL(item.thumb, 560, 316) else server?.imageURL(item.posterPath, 400, 600),
        Modifier.width(width.dp).aspectRatio(if (episode) 16 / 9f else 2 / 3f).clip(RoundedCornerShape(12.dp)),
    )
    if (screenWidth >= 700) {
        Row(Modifier.padding(horizontal = pagePadding), Arrangement.spacedBy(32.dp), Alignment.Bottom) {
            Picture(if (episode) 280 else 210)
            HeaderText(data, Modifier.weight(1f))
        }
    } else {
        Column(Modifier.padding(horizontal = pagePadding), Arrangement.spacedBy(20.dp)) {
            Picture(if (episode) 240 else 150)
            HeaderText(data, Modifier)
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun HeaderText(data: DetailData, modifier: Modifier) {
    val ui = LocalUi.current
    val app = ui.app
    val item = data.item
    val facts = listOfNotNull(
        item.grandparentTitle.takeIf { item.type == "episode" },
        item.episodeCode,
        item.year?.toString(),
        item.contentRating,
        item.durationText.takeIf { item.isPlayable },
        item.childCount?.takeIf { item.type == "show" }?.let { plural(it, "season") },
        item.audienceRating?.let { "★ %.1f".format(it) },
        app.serverName(item.serverID).takeIf { app.hasSeveralServers },
    ).filter { it.isNotEmpty() }
    Column(modifier) {
        Text(if (item.type == "season") "${item.parentTitle.orEmpty()} · ${item.title}" else item.title, fontSize = 28.sp, lineHeight = 34.sp, fontWeight = Heavy)
        if (!item.tagline.isNullOrEmpty()) Text(item.tagline, color = Subtle, fontStyle = FontStyle.Italic)
        Text(facts.joinToString("  ·  "), Modifier.padding(top = 8.dp), Subtle)
        if (item.genres.isNotEmpty()) Text(item.genres.take(4).joinToString(", "), color = Faint)
        FlowRow(Modifier.padding(top = 18.dp), Arrangement.spacedBy(12.dp), Arrangement.spacedBy(12.dp)) {
            val resumable = item.progress != null
            if (!item.isCollection) {
                PrimaryButton(
                    if (resumable) "Resume" else if (item.isContainer) "Play Next Episode" else "Play",
                    Icons.Rounded.PlayArrow,
                    Modifier.autofocus("play", first = true),
                ) { app.play(item) }
            }
            if (resumable) SecondaryButton("From the Start", Icons.Rounded.Replay) { app.play(PlayRequest(item).copy(resume = false)) }
            data.extras.firstOrNull { it.isTrailer }?.let { trailer -> SecondaryButton("Trailer", Icons.Outlined.Movie) { ui.open(trailer) } }
            if (item.isPlayable || item.isContainer) {
                SecondaryButton(if (item.isWatched) "Mark Unwatched" else "Mark Watched", if (item.isWatched) Icons.Rounded.RemoveDone else Icons.Rounded.DoneAll) {
                    app.setWatched(item, !item.isWatched)
                }
            }
            if (item.type == "show") {
                // Random episodes of this show, one after another, played privately like the Sleep Mix.
                SecondaryButton("Shuffle", Icons.Rounded.Shuffle) { app.play(PlayRequest(item, isPrivate = true).copy(resume = false, shuffleShow = MixShow(item))) }
                val inMix = item in SleepMix
                SecondaryButton(if (inMix) "In Sleep Mix" else "Add to Sleep Mix", if (inMix) Icons.Rounded.Bedtime else Icons.Outlined.Bedtime) { SleepMix.toggle(item) }
            }
            if (item.isPlayable || item.isContainer) SecondaryButton("Play Privately", Icons.Outlined.VisibilityOff) { app.play(item, isPrivate = true) }
            if (item.canBeManaged && app.serverFor(item)?.owned == true) {
                SecondaryButton("Manage", Icons.Rounded.MoreHoriz) { ui.showManageItem(item) { if (ui.stack.size > 1) ui.back(true) } }
            }
        }
    }
}

@Composable
private fun CastCard(role: PlexRole, item: PlexItem) {
    val ui = LocalUi.current
    Column(Modifier.width(110.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        FocusCard({ ui.push(Page.Person(role, item.serverID)) }, Modifier.autofocus("cast/${role.name}"), shape = CircleShape, enabled = role.tagID != null, label = role.name) {
            NetImage(ui.app.serverFor(item)?.imageURL(role.thumb, 200, 200), Modifier.size(96.dp)) {
                Text(role.name.take(1), Modifier.align(Alignment.Center), Faint, fontSize = 30.sp)
            }
        }
        Text(role.name, Modifier.padding(top = 8.dp), style = Small, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis, textAlign = TextAlign.Center)
        if (role.character != null) Text(role.character, color = Subtle, fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis, textAlign = TextAlign.Center)
    }
}

/** An episode of a season, or a playlist's video, with its picture and summary. */
@Composable
private fun EpisodeRow(item: PlexItem, inPlaylist: Boolean, playlistKey: String?) {
    val ui = LocalUi.current
    val narrow = screenWidth < 600
    FocusCard(
        { ui.app.play(PlayRequest(item).copy(playlistKey = playlistKey)) },
        Modifier.padding(horizontal = pagePadding, vertical = 6.dp).fillMaxWidth().autofocus("episode/${item.id}"),
        onLongClick = { ui.open(item) },
    ) {
        Row(Modifier.fillMaxWidth().background(Card).padding(10.dp), Arrangement.spacedBy(14.dp)) {
            Box(Modifier.width(if (narrow) 130.dp else 220.dp).aspectRatio(16 / 9f).clip(RoundedCornerShape(8.dp))) {
                NetImage(ui.app.serverFor(item)?.imageURL(item.landscapePath, 440, 248), Modifier.fillMaxSize())
                item.progress?.let { ProgressLine(it, Modifier.align(Alignment.BottomStart)) }
                Icon(Icons.Rounded.PlayCircle, null, Modifier.align(Alignment.Center).size(36.dp), Color(0xCCFFFFFF))
            }
            Column(Modifier.weight(1f)) {
                Row {
                    Text(
                        if (item.type == "episode" && !inPlaylist) "${item.index ?: ""}. ${item.title}" else item.cardTitle,
                        Modifier.weight(1f),
                        fontSize = 15.sp,
                        fontWeight = Bold,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                    )
                    if (item.isWatched) Icon(Icons.Rounded.CheckCircle, "Watched", Modifier.size(18.dp), Look.current.accent)
                }
                Text(
                    listOfNotNull(item.cardSubtitle.takeIf { inPlaylist && item.type == "episode" }, item.remainingText ?: item.durationText).joinToString("  ·  "),
                    color = Subtle,
                    style = Small,
                )
                if (!narrow && !item.summary.isNullOrEmpty()) {
                    Text(item.summary, Modifier.padding(top = 6.dp), Color(0xBBFFFFFF), fontSize = 14.sp, lineHeight = 19.sp, maxLines = 3, overflow = TextOverflow.Ellipsis)
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun Facts(item: PlexItem) {
    val media = item.media.firstOrNull()
    val facts = listOf(
        "Directed by" to item.directors.joinToString(", "),
        "Written by" to item.writers.take(4).joinToString(", "),
        "Studio" to item.studio.orEmpty(),
        "Video" to media?.videoResolution?.let { "${it.uppercase()} ${media.videoCodec.orEmpty().uppercase()}" }.orEmpty(),
    ).filter { it.second.isNotBlank() }
    FlowRow(Modifier.padding(pagePadding, 28.dp, pagePadding, 0.dp), Arrangement.spacedBy(40.dp), Arrangement.spacedBy(14.dp)) {
        for ((name, value) in facts) {
            Column {
                Text(name, color = Faint, fontSize = 12.sp)
                Text(value)
            }
        }
    }
}
