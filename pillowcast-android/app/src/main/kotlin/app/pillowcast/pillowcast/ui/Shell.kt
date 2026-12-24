package app.pillowcast.pillowcast.ui

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.focusGroup
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.PlaylistPlay
import androidx.compose.material.icons.rounded.AccountCircle
import androidx.compose.material.icons.rounded.Bedtime
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.DownloadForOffline
import androidx.compose.material.icons.rounded.Home
import androidx.compose.material.icons.rounded.Movie
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material.icons.rounded.Tv
import androidx.compose.material.icons.rounded.VideoLibrary
import androidx.compose.material3.Button
import androidx.compose.material3.Icon
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.NavigationBarItemDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.pillowcast.pillowcast.core.PlexLibrary
import app.pillowcast.pillowcast.core.Prefs
import app.pillowcast.pillowcast.core.UpdatePhase
import kotlinx.coroutines.launch

/** Browsing: the sidebar, top bar or tab bar, and the page that's open. */
@Composable
fun Shell() {
    val ui = LocalUi.current
    val wide = isWide
    val look = Look.current
    LaunchedEffect(Unit) {
        // Once, after signing in: choose how bedtime works.
        if (!Prefs.bool(Prefs.DID_BEDTIME_SETUP)) {
            Prefs.set(Prefs.DID_BEDTIME_SETUP, true)
            ui.showBedtimeSetup()
        }
    }
    BackHandler(ui.canGoBack()) { ui.back(wide) }

    Box(Modifier.fillMaxSize().background(look.background)) {
        when {
            ui.stack.size > 1 -> Pages(Modifier)
            wide && look == Look.SIDEBAR -> Row {
                Sidebar(Modifier.width(252.dp).fillMaxHeight().background(look.bar))
                Pages(Modifier.weight(1f).consumeWindowInsets(WindowInsets.safeDrawing.only(WindowInsetsSides.Start)))
            }
            wide -> Column {
                TopBar()
                Pages(Modifier.weight(1f).consumeWindowInsets(WindowInsets.safeDrawing.only(WindowInsetsSides.Top)))
            }
            else -> Column {
                Pages(Modifier.weight(1f).consumeWindowInsets(WindowInsets.safeDrawing.only(WindowInsetsSides.Bottom)))
                Tabs()
            }
        }
        UpdateBanner(Modifier.align(Alignment.BottomEnd))
    }
}

@Composable
private fun Pages(modifier: Modifier) {
    val ui = LocalUi.current
    val states = rememberSaveableStateHolder()
    AnimatedContent(ui.current, modifier.fillMaxSize(), { fadeIn() togetherWith fadeOut() }, label = "page") { entry ->
        CompositionLocalProvider(LocalEntry provides entry) {
            states.SaveableStateProvider("${ui.stack.indexOf(entry)}/${entry.page.key}") {
                Column(
                    Modifier.fillMaxSize().focusGroup().then(
                        // Artwork runs up behind the status bar; everything else stays below it.
                        if (entry.page is Page.Detail || entry.page == Page.Home) Modifier else Modifier.windowInsetsPadding(WindowInsets.safeDrawing),
                    ),
                ) {
                    when (val page = entry.page) {
                        Page.Home -> HomeScreen()
                        Page.Search -> SearchScreen()
                        Page.Mix -> SleepMixScreen()
                        Page.Playlists -> PlaylistsScreen()
                        Page.Settings -> SettingsScreen()
                        Page.Libraries -> Sidebar(Modifier.fillMaxSize(), libraryPage = true)
                        is Page.Library -> LibraryScreen(page.library)
                        is Page.Detail -> DetailScreen(page.item)
                        is Page.Person -> {
                            BackBar(page.title)
                            PersonScreen(page.role, page.serverID)
                        }
                        is Page.ServerSettings -> {
                            BackBar(page.title)
                            ServerSettingsScreen(page.server)
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun BackBar(title: String) {
    val ui = LocalUi.current
    Row(Modifier.fillMaxWidth().padding(8.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
        IconAction("Back", Icons.AutoMirrored.Rounded.ArrowBack) { ui.back(true) }
        Text(title, fontSize = 20.sp, fontWeight = Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

private val PlexLibrary.icon get() = if (type == "show") Icons.Rounded.Tv else Icons.Rounded.Movie

@Composable
private fun SideItem(icon: ImageVector, label: String, active: Boolean = false, onClick: () -> Unit) = FocusCard(
    onClick,
    Modifier.fillMaxWidth().semantics { selected = active },
    shape = RoundedCornerShape(10.dp),
) {
    val accent = Look.current.accent
    Row(
        Modifier.fillMaxWidth().background(if (active) accent.copy(alpha = 0.16f) else Color.Transparent).padding(horizontal = 14.dp, vertical = 12.dp),
        Arrangement.spacedBy(14.dp),
        Alignment.CenterVertically,
    ) {
        Icon(icon, null, Modifier.size(21.dp), if (active) accent else Subtle)
        Text(label, maxLines = 1, overflow = TextOverflow.Ellipsis, fontWeight = if (active) Bold else FontWeight.Medium)
    }
}

/** As a phone's Library tab ([libraryPage]): only what the tab bar doesn't have. */
@Composable
private fun Sidebar(modifier: Modifier, libraryPage: Boolean = false) {
    val ui = LocalUi.current
    val app = ui.app
    @Composable
    fun item(page: Page, icon: ImageVector, label: String = page.title) = SideItem(icon, label, ui.root.key == page.key) { ui.goTo(page) }

    Column(modifier.focusGroup().then(if (libraryPage) Modifier else Modifier.windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Start + WindowInsetsSides.Vertical)))) {
        if (libraryPage) {
            PageTitle("Library", Modifier.padding(pagePadding, 20.dp, pagePadding, 12.dp))
        } else {
            Row(Modifier.padding(20.dp, 22.dp, 20.dp, 18.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
                Logo(34.dp)
                Text("Pillowcast", fontSize = 20.sp, fontWeight = Heavy)
            }
        }
        Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(horizontal = 10.dp), Arrangement.spacedBy(3.dp)) {
            if (!libraryPage) {
                item(Page.Home, Icons.Rounded.Home, "Home")
                item(Page.Search, Icons.Rounded.Search)
                item(Page.Mix, Icons.Rounded.Bedtime)
            }
            item(Page.Playlists, Icons.AutoMirrored.Rounded.PlaylistPlay)
            for (server in app.servers) {
                Row(Modifier.padding(14.dp, 20.dp, 14.dp, 6.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
                    Text(server.name, Modifier.weight(1f), Subtle, fontSize = 13.sp, fontWeight = Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    ServerDot(server)
                }
                if (!server.isOnline && !server.isConnecting) SideItem(Icons.Rounded.Refresh, "Try Again") { app.scope.launch { app.reconnect(server.id) } }
                for (library in server.libraries) item(Page.Library(library), library.icon)
            }
        }
        Column(Modifier.padding(10.dp), Arrangement.spacedBy(3.dp)) {
            if (app.profiles.size > 1) SideItem(Icons.Rounded.AccountCircle, app.activeProfile?.title ?: "Profiles") { ui.showProfiles() }
            if (!libraryPage) item(Page.Settings, Icons.Rounded.Settings)
        }
    }
}

/** The Top 10 and Ember looks: everything the sidebar has, along the top. */
@Composable
private fun TopBar() {
    val ui = LocalUi.current
    val app = ui.app
    val look = Look.current
    val pills = look == Look.EMBER
    @Composable
    fun item(page: Page, label: String = page.title) {
        val active = ui.root.key == page.key
        FocusCard({ ui.goTo(page) }, Modifier.semantics { selected = active }, shape = CircleShape) {
            Text(
                label,
                Modifier.background(if (!pills) Color.Transparent else if (active) look.accent else look.surface)
                    .padding(horizontal = if (pills) 20.dp else 12.dp, vertical = 10.dp),
                if (pills && active) Color.Black else if (active) Color.White else Color(0xCCFFFFFF),
                fontSize = 15.sp,
                fontWeight = if (active) Heavy else FontWeight.SemiBold,
            )
        }
    }
    Row(
        Modifier.fillMaxWidth().background(look.background).windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal))
            .height(72.dp).padding(horizontal = pagePadding).focusGroup(),
        Arrangement.spacedBy(12.dp),
        Alignment.CenterVertically,
    ) {
        Logo(34.dp)
        Text("Pillowcast", fontSize = 20.sp, fontWeight = Heavy)
        Row(Modifier.weight(1f).horizontalScroll(rememberScrollState()).padding(4.dp), Arrangement.spacedBy(if (pills) 10.dp else 4.dp)) {
            item(Page.Home, "Home")
            for (server in app.servers) for (library in server.libraries) {
                item(Page.Library(library), if (app.hasSeveralServers) "${library.title} · ${server.name}" else library.title)
            }
            item(Page.Mix)
            item(Page.Playlists)
        }
        IconAction("Search", Icons.Rounded.Search) { ui.goTo(Page.Search) }
        if (app.profiles.size > 1) IconAction(app.activeProfile?.title ?: "Profiles", Icons.Rounded.AccountCircle) { ui.showProfiles() }
        IconAction("Settings", Icons.Rounded.Settings) { ui.goTo(Page.Settings) }
    }
}

/** Phones: along the bottom. */
@Composable
private fun Tabs() {
    val ui = LocalUi.current
    val look = Look.current
    val tabs = listOf(
        Triple(Page.Home, Icons.Rounded.Home, "Home"),
        Triple(Page.Search, Icons.Rounded.Search, "Search"),
        Triple(Page.Mix, Icons.Rounded.Bedtime, "Sleep Mix"),
        Triple(Page.Libraries, Icons.Rounded.VideoLibrary, "Library"),
        Triple(Page.Settings, Icons.Rounded.Settings, "Settings"),
    )
    NavigationBar(containerColor = look.bar) {
        for ((page, icon, label) in tabs) {
            NavigationBarItem(
                // A library opened from the Library tab still belongs to it.
                selected = ui.root == page || page == Page.Libraries && tabs.none { it.first == ui.root },
                onClick = { ui.goTo(page) },
                icon = { Icon(icon, null) },
                label = { Text(label, maxLines = 1, softWrap = false, overflow = TextOverflow.Visible, fontSize = 12.sp) },
                colors = NavigationBarItemDefaults.colors(
                    selectedIconColor = look.accent,
                    selectedTextColor = Color.White,
                    indicatorColor = look.accent.copy(alpha = 0.18f),
                    unselectedIconColor = Subtle,
                    unselectedTextColor = Subtle,
                ),
            )
        }
    }
}

/** A small card in the corner once a downloaded update is ready. */
@Composable
private fun UpdateBanner(modifier: Modifier) {
    val ui = LocalUi.current
    val updater = ui.updater
    var dismissed by remember { mutableStateOf<String?>(null) }
    val release = updater.ready ?: return
    if (updater.phase != UpdatePhase.READY || release.version == dismissed) return
    Column(
        modifier.windowInsetsPadding(WindowInsets.safeDrawing).padding(16.dp, 16.dp, 16.dp, if (isWide) 16.dp else 96.dp)
            .widthIn(max = 440.dp).background(Look.current.surface, RoundedCornerShape(14.dp)).padding(16.dp, 12.dp, 8.dp, 8.dp),
    ) {
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Icon(Icons.Rounded.DownloadForOffline, null, Modifier.size(28.dp), Look.current.accent)
            Column(Modifier.weight(1f)) {
                Text("Pillowcast ${release.version} is ready", fontWeight = Bold)
                Text(updater.message ?: "Android asks before installing it.", color = Subtle, style = Small)
            }
            IconAction("Hide until next time", Icons.Rounded.Close, size = 18.dp) { dismissed = release.version }
        }
        Row(Modifier.align(Alignment.End), verticalAlignment = Alignment.CenterVertically) {
            release.notes?.let { notes -> TextButton({ ui.showReleaseNotes(release.version, notes) }) { Text("What's New") } }
            Spacer(Modifier.width(8.dp))
            Button(updater::install) { Text("Install") }
        }
    }
}
