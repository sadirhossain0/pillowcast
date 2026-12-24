package app.pillowcast.pillowcast.ui

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.focusGroup
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.ArrowDropDown
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.pillowcast.pillowcast.R
import app.pillowcast.pillowcast.ServerState
import app.pillowcast.pillowcast.core.PlexItem
import app.pillowcast.pillowcast.core.canBeManaged
import coil3.compose.AsyncImage

/** The moon-and-pillow mark. */
@Composable
fun Logo(size: Dp) = Image(painterResource(R.drawable.logo), null, Modifier.size(size).clip(RoundedCornerShape(size * 0.24f)))

/** Artwork from a Plex server, faded in once loaded, over [placeholder]. */
@Composable
fun NetImage(url: String?, modifier: Modifier = Modifier, placeholder: @Composable BoxScope.() -> Unit = {}) {
    Box(modifier.background(Look.current.surface)) {
        placeholder()
        if (url != null) AsyncImage(url, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
    }
}

/** A card that grows and gets a ring when a TV remote or keyboard focuses it. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun FocusCard(
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    onLongClick: (() -> Unit)? = null,
    shape: Shape = RoundedCornerShape(12.dp),
    enabled: Boolean = true,
    label: String? = null,
    content: @Composable BoxScope.() -> Unit,
) {
    val source = remember { MutableInteractionSource() }
    val focused by source.collectIsFocusedAsState()
    val pressed by source.collectIsPressedAsState()
    val scale by animateFloatAsState(if (pressed) 0.97f else if (focused) 1.05f else 1f, label = "scale")
    Box(
        modifier
            .graphicsLayer {
                scaleX = scale
                scaleY = scale
                alpha = if (enabled) 1f else 0.5f
            }
            .border(2.5.dp, if (focused) Color.White else Color.Transparent, shape)
            .clip(shape)
            .combinedClickable(source, null, enabled = enabled, role = Role.Button, onLongClick = onLongClick, onClick = onClick)
            .semantics { if (label != null) contentDescription = label },
        content = content,
    )
}

/** A thin progress line along the bottom of a card. */
@Composable
fun ProgressLine(value: Float, modifier: Modifier = Modifier) {
    val brush = Look.current.gradient
    Box(
        modifier.fillMaxWidth().height(4.dp).drawBehind {
            drawRect(Color(0x66000000))
            drawRect(brush, size = size.copy(width = size.width * value.coerceIn(0f, 1f)))
        },
    )
}

@Composable
private fun BoxScope.TitlePlaceholder(title: String) =
    Text(title, Modifier.align(Alignment.Center).padding(10.dp), Faint, fontSize = 13.sp, textAlign = TextAlign.Center, maxLines = 3)

@Composable
private fun CardTitles(title: String, subtitle: String) {
    Text(title, Modifier.padding(top = 8.dp), fontSize = 14.sp, lineHeight = 19.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
    Text(subtitle, color = Subtle, fontSize = 12.sp, lineHeight = 16.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
}

/** A tall poster card: movies, shows, seasons, collections, playlists. */
@Composable
fun PosterCard(item: PlexItem, modifier: Modifier = Modifier.width(150.dp), focusKey: String = "poster/${item.id}", first: Boolean = false) {
    val ui = LocalUi.current
    val server = ui.app.serverFor(item)
    Column(modifier) {
        FocusCard(
            onClick = { ui.open(item) },
            onLongClick = { ui.showManageItem(item) }.takeIf { item.canBeManaged && server?.owned == true },
            label = item.cardTitle,
            modifier = Modifier.fillMaxWidth().aspectRatio(2 / 3f).autofocus(focusKey, first),
        ) {
            NetImage(server?.imageURL(item.posterPath, 300, 450), Modifier.fillMaxSize()) { TitlePlaceholder(item.cardTitle) }
            item.progress?.let { ProgressLine(it, Modifier.align(Alignment.BottomStart)) }
            val corner = Modifier.align(Alignment.TopEnd).padding(6.dp)
            val unwatched = item.unwatchedCount
            if (unwatched != null) {
                Text(
                    "$unwatched",
                    corner.background(Look.current.gradient, RoundedCornerShape(10.dp)).padding(horizontal = 7.dp, vertical = 1.dp),
                    Color.Black,
                    fontSize = 11.sp,
                    fontWeight = Bold,
                )
            } else if (!item.isWatched && item.isPlayable && item.progress == null) {
                Box(corner.size(10.dp).background(Look.current.gradient, CircleShape))
            }
        }
        CardTitles(item.cardTitle, item.cardSubtitle)
    }
}

/** A wide card: Continue Watching, episodes, extras. */
@Composable
fun LandscapeCard(
    item: PlexItem,
    focusKey: String,
    width: Dp = 280.dp,
    subtitle: String = item.remainingText ?: item.cardSubtitle,
    first: Boolean = false,
    onLongClick: (() -> Unit)? = null,
    onClick: () -> Unit,
) {
    val server = LocalUi.current.app.serverFor(item)
    Column(Modifier.width(width)) {
        FocusCard(onClick, Modifier.fillMaxWidth().aspectRatio(16 / 9f).autofocus(focusKey, first), onLongClick, label = item.cardTitle) {
            NetImage(server?.imageURL(item.landscapePath, 560, 316), Modifier.fillMaxSize()) { TitlePlaceholder(item.cardTitle) }
            item.progress?.let { ProgressLine(it, Modifier.align(Alignment.BottomStart)) }
            if (item.isWatched && item.type == "episode") {
                Icon(
                    Icons.Rounded.Check,
                    "Watched",
                    Modifier.align(Alignment.TopEnd).padding(6.dp).background(Color(0xAA000000), CircleShape).padding(2.dp).size(14.dp),
                    Look.current.accent,
                )
            }
        }
        CardTitles(item.cardTitle, subtitle)
    }
}

@Composable
fun PageTitle(text: String, modifier: Modifier = Modifier) =
    Text(text, modifier.semantics { heading() }, style = MaterialTheme.typography.headlineSmall, fontWeight = Heavy)

@Composable
fun ShelfTitle(text: String, modifier: Modifier = Modifier) =
    Text(text, modifier.semantics { heading() }, fontSize = 20.sp, fontWeight = Bold)

/** A titled, horizontally scrolling row of cards. */
@Composable
fun Shelf(title: String, content: LazyListScope.() -> Unit) = Column(Modifier.padding(top = 26.dp)) {
    val pad = pagePadding
    ShelfTitle(title, Modifier.padding(start = pad, end = pad, bottom = 10.dp))
    // Room above and below, so a focused card isn't cut off as it grows.
    LazyRow(Modifier.focusGroup(), contentPadding = PaddingValues(pad, 6.dp), horizontalArrangement = Arrangement.spacedBy(16.dp), content = content)
}

/** A small green or red dot: whether a server is reachable. */
@Composable
fun ServerDot(state: ServerState) {
    if (state.isConnecting) {
        CircularProgressIndicator(Modifier.size(10.dp), strokeWidth = 1.5.dp)
    } else {
        val online = state.isOnline
        Box(Modifier.size(8.dp).background(if (online) Online else Offline, CircleShape).semantics { contentDescription = if (online) "Online" else "Offline" })
    }
}

/** The main action on a page. */
@Composable
fun PrimaryButton(label: String, icon: ImageVector, modifier: Modifier = Modifier, enabled: Boolean = true, onClick: () -> Unit) =
    FocusCard(onClick, modifier, shape = CircleShape, enabled = enabled) {
        Row(Modifier.background(Look.current.gradient).padding(horizontal = 22.dp, vertical = 12.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
            Icon(icon, null, Modifier.size(22.dp), Color.Black)
            Text(label, color = Color.Black, fontSize = 15.sp, fontWeight = Bold)
        }
    }

/** A quieter pill button beside [PrimaryButton]. */
@Composable
fun SecondaryButton(label: String, icon: ImageVector? = null, modifier: Modifier = Modifier, color: Color = Color(0x1FFFFFFF), onClick: () -> Unit) =
    FocusCard(onClick, modifier, shape = CircleShape) {
        Row(Modifier.background(color).padding(horizontal = 18.dp, vertical = 12.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
            if (icon != null) Icon(icon, null, Modifier.size(20.dp))
            Text(label, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
        }
    }

@Composable
fun IconAction(label: String, icon: ImageVector, modifier: Modifier = Modifier, size: Dp = 24.dp, tint: Color = Color.White, onClick: () -> Unit) =
    FocusCard(onClick, modifier, shape = CircleShape, label = label) { Icon(icon, null, Modifier.padding(11.dp).size(size), tint) }

/** Loading, empty and error states, the same everywhere. */
@Composable
fun StatusMessage(text: String, icon: ImageVector? = null, loading: Boolean = false, action: String? = null, onAction: () -> Unit = {}) = Column(
    Modifier.fillMaxWidth().heightIn(min = 220.dp).padding(32.dp),
    Arrangement.spacedBy(16.dp, Alignment.CenterVertically),
    Alignment.CenterHorizontally,
) {
    if (loading) CircularProgressIndicator(Modifier.size(28.dp), strokeWidth = 2.5.dp) else if (icon != null) Icon(icon, null, Modifier.size(44.dp), Faint)
    Text(text, color = Subtle, fontSize = 15.sp, textAlign = TextAlign.Center)
    if (action != null) SecondaryButton(action, Icons.Rounded.Refresh, onClick = onAction)
}

// Rows for Settings, menus and the player's panels

/** A line you can choose, with a ring when a remote or keyboard is on it. */
@Composable
fun ListRow(
    title: String,
    modifier: Modifier = Modifier,
    subtitle: String? = null,
    icon: ImageVector? = null,
    color: Color = Color.White,
    enabled: Boolean = true,
    onClick: (() -> Unit)? = null,
    trailing: @Composable RowScope.() -> Unit = {},
) {
    val source = remember { MutableInteractionSource() }
    val focused by source.collectIsFocusedAsState()
    val shape = RoundedCornerShape(12.dp)
    Row(
        modifier
            .fillMaxWidth()
            .border(2.dp, if (focused) Color.White else Color.Transparent, shape)
            .clip(shape)
            .then(if (onClick != null) Modifier.clickable(source, androidx.compose.material3.ripple(), enabled, role = Role.Button, onClick = onClick) else Modifier)
            .heightIn(min = 52.dp)
            .padding(horizontal = 16.dp, vertical = 10.dp),
        Arrangement.spacedBy(14.dp),
        Alignment.CenterVertically,
    ) {
        if (icon != null) Icon(icon, null, Modifier.size(22.dp), if (color == Color.White) Subtle else color)
        Column(Modifier.weight(1f)) {
            Text(title, color = if (enabled) color else Faint, fontSize = 16.sp)
            if (!subtitle.isNullOrEmpty()) Text(subtitle, color = Subtle, style = Small)
        }
        trailing()
    }
}

@Composable
fun ToggleRow(title: String, value: Boolean, modifier: Modifier = Modifier, subtitle: String? = null, icon: ImageVector? = null, enabled: Boolean = true, onChange: (Boolean) -> Unit) =
    ListRow(title, modifier.semantics { contentDescription = "$title, ${if (value) "on" else "off"}" }, subtitle, icon, enabled = enabled, onClick = { onChange(!value) }) {
        Switch(value, null, enabled = enabled)
    }

@Composable
fun <T> ChoiceRow(title: String, value: T, options: List<Pair<T, String>>, subtitle: String? = null, modifier: Modifier = Modifier, onChange: (T) -> Unit) {
    var open by remember { mutableStateOf(false) }
    ListRow(title, modifier, subtitle, onClick = { open = true }) {
        Box(Modifier.widthIn(max = 190.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    options.firstOrNull { it.first == value }?.second ?: "$value".ifEmpty { "Not set" },
                    Modifier.weight(1f, fill = false),
                    Look.current.accent,
                    fontSize = 15.sp,
                    textAlign = TextAlign.End,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
                Icon(Icons.Rounded.ArrowDropDown, null, tint = Look.current.accent)
            }
            DropdownMenu(open, { open = false }) {
                for ((option, label) in options) {
                    DropdownMenuItem(
                        { Text(label) },
                        {
                            open = false
                            if (option != value) onChange(option)
                        },
                        if (option == value) Modifier.focusNow() else Modifier,
                        trailingIcon = { if (option == value) Icon(Icons.Rounded.Check, "Chosen", tint = Look.current.accent) },
                    )
                }
            }
        }
    }
}

@Composable
fun SectionTitle(text: String, modifier: Modifier = Modifier) =
    Text(text.uppercase(), modifier.semantics { heading() }, Look.current.accent, fontSize = 12.sp, letterSpacing = 1.2.sp, fontWeight = Bold)

@Composable
fun Section(title: String, content: @Composable () -> Unit) = Column(Modifier.padding(top = 24.dp).widthIn(max = 820.dp)) {
    SectionTitle(title)
    Spacer(Modifier.height(6.dp))
    Column(Modifier.background(Card, RoundedCornerShape(14.dp))) { content() }
}
