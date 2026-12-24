package app.pillowcast.pillowcast.player

import android.graphics.BitmapFactory
import android.graphics.ColorMatrix
import android.graphics.ColorMatrixColorFilter
import android.graphics.Paint
import android.graphics.Typeface
import android.view.SurfaceView
import android.view.TextureView
import androidx.activity.compose.BackHandler
import androidx.annotation.OptIn
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.focusGroup
import androidx.compose.foundation.focusable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.horizontalDrag
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.PlaylistPlay
import androidx.compose.material.icons.outlined.Brightness2
import androidx.compose.material.icons.outlined.NightsStay
import androidx.compose.material.icons.outlined.Subtitles
import androidx.compose.material.icons.outlined.VisibilityOff
import androidx.compose.material.icons.outlined.WbSunny
import androidx.compose.material.icons.rounded.Bedtime
import androidx.compose.material.icons.rounded.Block
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material.icons.rounded.Forward30
import androidx.compose.material.icons.rounded.History
import androidx.compose.material.icons.rounded.Keyboard
import androidx.compose.material.icons.rounded.MoreHoriz
import androidx.compose.material.icons.rounded.NightsStay
import androidx.compose.material.icons.rounded.Pause
import androidx.compose.material.icons.rounded.PictureInPictureAlt
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Replay10
import androidx.compose.material.icons.rounded.Shuffle
import androidx.compose.material.icons.rounded.SkipNext
import androidx.compose.material.icons.rounded.Snooze
import androidx.compose.material.icons.rounded.Speed
import androidx.compose.material.icons.rounded.WbTwilight
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEvent
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.isShiftPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.key.utf16CodePoint
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.media3.common.Player
import androidx.media3.common.text.CueGroup
import androidx.media3.common.util.UnstableApi
import androidx.media3.ui.CaptionStyleCompat
import androidx.media3.ui.SubtitleView
import app.pillowcast.pillowcast.core.Prefs
import app.pillowcast.pillowcast.core.SleepCommand
import app.pillowcast.pillowcast.core.SleepMode
import app.pillowcast.pillowcast.core.SleepTimer
import app.pillowcast.pillowcast.core.formatTime
import app.pillowcast.pillowcast.core.minutesText
import app.pillowcast.pillowcast.core.plural
import app.pillowcast.pillowcast.ui.Bold
import app.pillowcast.pillowcast.ui.Faint
import app.pillowcast.pillowcast.ui.FocusCard
import app.pillowcast.pillowcast.ui.Heavy
import app.pillowcast.pillowcast.ui.IconAction
import app.pillowcast.pillowcast.ui.ListRow
import app.pillowcast.pillowcast.ui.LocalUi
import app.pillowcast.pillowcast.ui.Look
import app.pillowcast.pillowcast.ui.NetImage
import app.pillowcast.pillowcast.ui.Offline
import app.pillowcast.pillowcast.ui.PrefToggle
import app.pillowcast.pillowcast.ui.PrimaryButton
import app.pillowcast.pillowcast.ui.SecondaryButton
import app.pillowcast.pillowcast.ui.SectionTitle
import app.pillowcast.pillowcast.ui.Small
import app.pillowcast.pillowcast.ui.Subtle
import app.pillowcast.pillowcast.ui.ToggleRow
import app.pillowcast.pillowcast.ui.focusNow
import app.pillowcast.pillowcast.ui.screenWidth
import kotlinx.coroutines.delay
import kotlin.math.ceil
import kotlin.math.roundToInt

private enum class Panel { SLEEP, TRACKS, SPEED, MORE, KEYS }

/** Full-screen video with Pillowcast's own controls. [enterPip] is null where there's no picture in picture. */
@Composable
fun PlayerScreen(c: PlayerController, inPip: Boolean, enterPip: (() -> Unit)?) {
    val ui = LocalUi.current
    var showControls by remember { mutableStateOf(true) }
    var panel by remember { mutableStateOf<Panel?>(null) }

    /** Counts up with every touch, to start the hiding countdown again. */
    var touched by remember { mutableIntStateOf(0) }
    val root = remember { FocusRequester() }
    val playPause = remember { FocusRequester() }
    val close = ui.app::closePlayer

    fun show() {
        showControls = true
        touched++
    }
    LaunchedEffect(touched, c.isPlaying, panel) {
        // Show the controls when playback stops, so it's clear what happened.
        if (!c.isPlaying && !c.isBuffering) showControls = true
        delay(if (ui.isTV) 5000 else 3000)
        while (c.isScrubbing) delay(500)
        if (c.isPlaying && panel == null) showControls = false
    }
    val visible = (showControls || !c.isPlaying && !c.isBuffering) && panel == null && !inPip
    // With a remote: something always has the focus, also when a card or button that had it goes away.
    val card = c.skipMarkerLabel != null || c.upNextSecondsLeft != null || c.stillWatchingLeft != null || c.pausedBySleepTimer || c.errorMessage != null
    LaunchedEffect(visible, panel, card) {
        if (panel != null || visible && !ui.isTV || card) return@LaunchedEffect
        withFrameNanos {}
        runCatching { (if (visible) playPause else root).requestFocus() }
    }

    // On a TV, Back first hides the controls; a second Back leaves the player.
    BackHandler {
        when {
            panel != null -> panel = null
            ui.isTV && visible && c.isPlaying -> showControls = false
            else -> close()
        }
    }

    fun key(e: KeyEvent): Boolean {
        if (e.type != KeyEventType.KeyDown || panel != null) return false
        fun done(action: () -> Unit): Boolean {
            action()
            show()
            return true
        }
        c.noteActivity()
        when (e.key) {
            Key.MediaPlayPause -> return done(c::togglePlayPause)
            Key.MediaPlay -> return done(c::play)
            Key.MediaPause, Key.MediaStop -> return done(c::pause)
            Key.MediaFastForward -> return done { c.skip(30) }
            Key.MediaRewind -> return done { c.skip(-10) }
            Key.MediaNext -> return done(c::playNext)
        }
        if (ui.isTV) {
            // With the controls hidden, the arrows seek and OK plays or pauses.
            if (visible) {
                touched++
                return false
            }
            return when (e.key) {
                Key.DirectionCenter, Key.Enter, Key.NumPadEnter, Key.ButtonA -> done(c::togglePlayPause)
                Key.DirectionLeft -> done { c.skip(-10) }
                Key.DirectionRight -> done { c.skip(30) }
                Key.DirectionUp, Key.DirectionDown -> done {}
                else -> false
            }
        }
        if (e.utf16CodePoint == '?'.code) return done { panel = Panel.KEYS }
        if (e.isCtrlPressed) {
            return when {
                e.key == Key.DirectionRight -> done(c::playNext)
                e.key == Key.P && e.isShiftPressed -> done(c::togglePrivate)
                else -> false
            }
        }
        fun speed(step: Int) = done { c.chooseSpeed(PlayerController.speeds.let { it[(it.indexOf(c.speed) + step).coerceIn(it.indices)] }) }
        return when (e.key) {
            Key.Spacebar, Key.K -> done(c::togglePlayPause)
            Key.DirectionLeft, Key.J -> done { c.skip(-10) }
            Key.DirectionRight, Key.L -> done { c.skip(30) }
            Key.S -> done(c::skipMarker)
            Key.N -> done(c::playNext)
            Key.RightBracket -> speed(1)
            Key.LeftBracket -> speed(-1)
            Key.Backslash -> done { c.chooseSpeed(1f) }
            Key.T -> done { panel = Panel.SLEEP }
            Key.D -> done(c::toggleScreenDimmed)
            Key.Z -> done(c::snooze)
            Key.Escape -> done(close)
            else -> false
        }
    }

    Box(Modifier.fillMaxSize().background(Color.Black).onKeyEvent(::key)) {
        // Under the controls, so a tap on the picture never waits for a button, or the other way round.
        Box(
            Modifier.fillMaxSize().focusRequester(root).focusable().semantics { contentDescription = "Video" }.pointerInput(c) {
                detectTapGestures(
                    onDoubleTap = { at ->
                        c.noteActivity()
                        when {
                            at.x < size.width / 3 -> {
                                c.skip(-10)
                                c.flash("−10 seconds")
                            }
                            at.x > size.width * 2 / 3 -> {
                                c.skip(30)
                                c.flash("+30 seconds")
                            }
                            else -> c.togglePlayPause()
                        }
                    },
                    onTap = {
                        c.noteActivity()
                        if (panel != null) panel = null else if (showControls && c.isPlaying) showControls = false else show()
                    },
                )
            },
        ) {
            (c.engine as? ExoEngine)?.let { Picture(it, c, raised = visible) }
            // Dim Screen: the picture goes dark while the sound plays on.
            val dimmed by animateFloatAsState(if (c.isScreenDimmed) 1f else 0f, tween(600), label = "dim")
            if (dimmed > 0) Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = dimmed)))
        }
        if (inPip) return@Box

        AnimatedVisibility(visible, enter = fadeIn(), exit = fadeOut()) { Controls(c, enterPip, playPause, ::show, close) { panel = it } }
        if (c.isBuffering && c.errorMessage == null) CircularProgressIndicator(Modifier.align(Alignment.Center).size(44.dp), Color(0xB3FFFFFF), 3.dp)
        if (panel == null) {
            c.skipMarkerLabel?.let { label ->
                SecondaryButton(label, Icons.Rounded.SkipNext, Modifier.align(Alignment.BottomEnd).safeDrawingPadding().padding(28.dp, if (visible) 130.dp else 40.dp).focusNow(), Color(0xE6303030), c::skipMarker)
            }
            if (c.upNextSecondsLeft != null && c.nextItem != null) UpNext(c, raised = visible)
        }
        when {
            c.stillWatchingLeft != null -> StillWatching(c)
            c.sleepTimer.isFading -> FadingBanner(c)
        }
        when {
            c.errorMessage != null -> ErrorCard(c, close)
            c.pausedBySleepTimer && panel == null -> SleptCard(c)
        }
        panel?.let { open -> SidePanel { PanelContent(open, c) { panel = it } } }
        c.toast?.let { text ->
            Text(
                text,
                Modifier.align(Alignment.TopCenter).safeDrawingPadding().padding(24.dp, 76.dp).widthIn(max = 520.dp)
                    .background(Look.current.surface.copy(alpha = 0.94f), RoundedCornerShape(22.dp)).padding(18.dp, 10.dp),
                textAlign = TextAlign.Center,
            )
        }
    }
}

// The picture

/** The video, its subtitles, and the bedtime look. */
@OptIn(UnstableApi::class)
@Composable
private fun BoxScope.Picture(engine: ExoEngine, c: PlayerController, raised: Boolean) {
    val (width, height) = c.videoSize
    val level by animateFloatAsState(c.bedtimeLevel, tween(800), label = "bedtime")
    // A plain surface gives the best picture and battery life. Only a texture can be tinted, for the last minutes.
    val tinted = c.bedtimeLevel > 0
    val video = Modifier.align(Alignment.Center).aspectRatio(width.toFloat() / height, matchHeightConstraintsFirst = isWider(width, height))
    if (tinted) {
        val paint = remember { Paint() }
        AndroidView(
            { TextureView(it).also(engine.player::setVideoTextureView) },
            video,
            onRelease = engine.player::clearVideoTextureView,
        ) { view ->
            // Less light, and least of all blue.
            paint.colorFilter = ColorMatrixColorFilter(ColorMatrix().apply { setScale(1 - 0.40f * level, 1 - 0.62f * level, 1 - 0.80f * level, 1f) })
            view.setLayerPaint(paint)
        }
    } else {
        AndroidView({ SurfaceView(it).also(engine.player::setVideoSurfaceView) }, video, onRelease = engine.player::clearVideoSurfaceView)
    }

    var subtitles by remember { mutableStateOf<SubtitleView?>(null) }
    DisposableEffect(engine) {
        val listener = object : Player.Listener {
            override fun onCues(cueGroup: CueGroup) {
                subtitles?.setCues(cueGroup.cues)
            }
        }
        engine.player.addListener(listener)
        onDispose { engine.player.removeListener(listener) }
    }
    val background = Prefs.string(Prefs.SUBTITLE_BACKGROUND)
    val scale = Prefs.int(Prefs.SUBTITLE_SIZE) / 100f
    // By the shorter side, so it's as big on a phone held upright as on its side.
    val screen = androidx.compose.ui.platform.LocalWindowInfo.current.containerSize
    val textSize = SubtitleView.DEFAULT_TEXT_SIZE_FRACTION * scale * minOf(screen.width, screen.height)
    AndroidView(
        { context -> SubtitleView(context).apply { setApplyEmbeddedFontSizes(false) }.also { subtitles = it } },
        Modifier.fillMaxSize().padding(bottom = if (raised) 96.dp else 0.dp),
    ) { view ->
        view.setFixedTextSize(android.util.TypedValue.COMPLEX_UNIT_PX, textSize)
        view.setStyle(
            CaptionStyleCompat(
                android.graphics.Color.WHITE,
                if (background == "box") 0xA6000000.toInt() else 0,
                0,
                if (background == "shadow") CaptionStyleCompat.EDGE_TYPE_DROP_SHADOW else CaptionStyleCompat.EDGE_TYPE_NONE,
                android.graphics.Color.BLACK,
                Typeface.DEFAULT_BOLD,
            ),
        )
        view.setCues(engine.player.currentCues.cues)
    }
}

/** Whether the screen is wider than the video, so the height decides its size. */
@Composable
private fun isWider(width: Int, height: Int): Boolean {
    val screen = androidx.compose.ui.platform.LocalWindowInfo.current.containerSize
    return screen.width.toLong() * height > screen.height.toLong() * width
}

// Controls

@Composable
private fun Controls(c: PlayerController, enterPip: (() -> Unit)?, playPause: FocusRequester, touched: () -> Unit, close: () -> Unit, open: (Panel) -> Unit) {
    val isTV = LocalUi.current.isTV
    val phone = !isTV && screenWidth < 1000
    val narrow = screenWidth < 600
    val timer = c.sleepTimer

    fun act(action: () -> Unit): () -> Unit = {
        action()
        touched()
    }

    @Composable
    fun PlayPause(modifier: Modifier, size: Dp) = IconAction(
        if (c.isPlaying) "Pause" else "Play",
        if (c.isPlaying) Icons.Rounded.Pause else Icons.Rounded.PlayArrow,
        modifier,
        size,
        onClick = act(c::togglePlayPause),
    )

    Box(
        Modifier.fillMaxSize().background(
            Brush.verticalGradient(0f to Color(0xB3000000), 0.24f to Color.Transparent, 0.6f to Color.Transparent, 1f to Color(0xD9000000)),
        ).safeDrawingPadding().focusGroup(),
    ) {
        Row(Modifier.fillMaxWidth().padding(8.dp, 8.dp, 16.dp, 0.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
            IconAction("Back", Icons.AutoMirrored.Rounded.ArrowBack, onClick = close)
            Column(Modifier.weight(1f)) {
                Text(c.title, fontSize = 18.sp, fontWeight = Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                if (c.subtitle.isNotEmpty()) Text(c.subtitle, color = Subtle, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            if (c.isSleepMix) Badge(if (c.mixLabel == "Shuffle") Icons.Rounded.Shuffle else Icons.Rounded.Bedtime, c.mixLabel)
            if (c.isPrivate && !(narrow && c.isSleepMix)) Badge(Icons.Outlined.VisibilityOff, "Private")
            if (timer.isActive) {
                FocusCard({ open(Panel.SLEEP) }, shape = CircleShape) {
                    Badge(Icons.Rounded.NightsStay, if (timer.mode == SleepMode.COUNTDOWN || narrow) timer.shortLabel else timer.endOfItemLabel)
                }
            }
        }
        if (phone) {
            val round = Modifier.background(Color(0x40000000), CircleShape)
            Row(Modifier.align(Alignment.Center), Arrangement.spacedBy(32.dp), Alignment.CenterVertically) {
                IconAction("Back 10 seconds", Icons.Rounded.Replay10, round, 34.dp, onClick = act { c.skip(-10) })
                // While loading, the spinner is here.
                if (c.isBuffering) Spacer(Modifier.size(78.dp)) else PlayPause(round, 56.dp)
                IconAction("Forward 30 seconds", Icons.Rounded.Forward30, round, 34.dp, onClick = act { c.skip(30) })
            }
        }
        Column(Modifier.align(Alignment.BottomCenter).padding(bottom = 8.dp)) {
            Scrubber(c, touched)
            Row(Modifier.fillMaxWidth().padding(horizontal = 10.dp).focusGroup(), verticalAlignment = Alignment.CenterVertically) {
                if (!phone) {
                    PlayPause(Modifier.focusRequester(playPause), 32.dp)
                    IconAction("Back 10 seconds", Icons.Rounded.Replay10, onClick = act { c.skip(-10) })
                    IconAction("Forward 30 seconds", Icons.Rounded.Forward30, onClick = act { c.skip(30) })
                }
                Text(
                    "${formatTime(c.currentTime)} / ${formatTime(c.duration)}",
                    Modifier.weight(1f).padding(horizontal = 10.dp),
                    fontSize = if (narrow) 12.sp else 14.sp,
                    maxLines = 1,
                )
                if (c.nextItem != null) IconAction("Next episode", Icons.Rounded.SkipNext, onClick = act(c::playNext))
                if (!narrow) IconAction("Speed", Icons.Rounded.Speed, tint = if (c.speed == 1f) Color.White else Look.current.accent) { open(Panel.SPEED) }
                IconAction("Audio and subtitles", Icons.Outlined.Subtitles) { open(Panel.TRACKS) }
                IconAction("Sleep timer", if (timer.isActive) Icons.Rounded.NightsStay else Icons.Outlined.NightsStay, tint = if (timer.isActive) Look.current.accent else Color.White) {
                    open(Panel.SLEEP)
                }
                if (c.isScreenDimmed) IconAction("Bring the picture back", Icons.Outlined.WbSunny, tint = Look.current.accent, onClick = act(c::toggleScreenDimmed))
                if (enterPip != null && !narrow) IconAction("Picture in picture", Icons.Rounded.PictureInPictureAlt, onClick = enterPip)
                IconAction("More", Icons.Rounded.MoreHoriz) { open(Panel.MORE) }
            }
        }
    }
}

@Composable
private fun Badge(icon: ImageVector, text: String) =
    Row(Modifier.background(Color(0x33FFFFFF), CircleShape).padding(10.dp, 5.dp), Arrangement.spacedBy(6.dp), Alignment.CenterVertically) {
        Icon(icon, null, Modifier.size(15.dp), Look.current.accent)
        Text(text, style = Small, maxLines = 1)
    }

/** The timeline, with the server's preview pictures above it while dragging. A remote moves it with left and right. */
@Composable
private fun Scrubber(c: PlayerController, touched: () -> Unit) {
    val look = Look.current
    val total = c.duration.coerceAtLeast(1.0)
    var dragging by remember { mutableStateOf<Float?>(null) }
    val source = remember { MutableInteractionSource() }
    val focused by source.collectIsFocusedAsState()
    val latest by rememberUpdatedState(total)

    fun finish() {
        dragging?.let { c.seek(it * latest) }
        dragging = null
        c.isScrubbing = false
        touched()
    }
    // With a remote: goes there once you stop pressing.
    var presses by remember { mutableIntStateOf(0) }
    LaunchedEffect(presses) {
        if (presses == 0) return@LaunchedEffect
        delay(700)
        finish()
    }
    DisposableEffect(c) { onDispose { c.isScrubbing = false } }

    val fraction = dragging ?: (c.currentTime / total).toFloat().coerceIn(0f, 1f)
    BoxWithConstraints(Modifier.fillMaxWidth().padding(horizontal = 20.dp)) {
        dragging?.let { Preview(c, it, maxWidth) }
        Canvas(
            Modifier.fillMaxWidth().height(36.dp)
                .semantics {
                    contentDescription = "Timeline"
                    stateDescription = "${formatTime(fraction * total)} of ${formatTime(total)}"
                }
                .onKeyEvent { e ->
                    val step = when (e.key) {
                        Key.DirectionLeft -> -10
                        Key.DirectionRight -> 30
                        else -> return@onKeyEvent false
                    }
                    if (e.type == KeyEventType.KeyDown) {
                        c.isScrubbing = true
                        dragging = (fraction + step / latest).toFloat().coerceIn(0f, 1f)
                        presses++
                        touched()
                    }
                    true
                }
                .focusable(interactionSource = source)
                .pointerInput(c) {
                    awaitEachGesture {
                        val down = awaitFirstDown()
                        c.isScrubbing = true
                        dragging = (down.position.x / size.width).coerceIn(0f, 1f)
                        touched()
                        val ended = horizontalDrag(down.id) {
                            dragging = (it.position.x / size.width).coerceIn(0f, 1f)
                            it.consume()
                        }
                        if (ended) {
                            finish()
                        } else {
                            dragging = null
                            c.isScrubbing = false
                        }
                    }
                },
        ) {
            val thick = if (focused || dragging != null) 7.dp.toPx() else 4.dp.toPx()
            val y = size.height / 2 - thick / 2
            val round = CornerRadius(thick / 2)
            drawRoundRect(Color(0x40FFFFFF), Offset(0f, y), Size(size.width, thick), round)
            // Where the intro and credits are.
            for (m in c.item?.markers.orEmpty()) {
                val start = (m.start / total).toFloat().coerceIn(0f, 1f) * size.width
                val end = (m.end / total).toFloat().coerceIn(0f, 1f) * size.width
                drawRect(look.glow.copy(alpha = 0.4f), Offset(start, y), Size((end - start).coerceAtLeast(2f), thick))
            }
            drawRoundRect(look.accent, Offset(0f, y), Size(size.width * fraction, thick), round)
            drawCircle(Color.White, (if (focused || dragging != null) 10.dp else 7.dp).toPx(), Offset(size.width * fraction, size.height / 2))
        }
    }
}

@Composable
private fun Preview(c: PlayerController, fraction: Float, width: Dp) {
    val seconds = fraction * c.duration
    val frame = c.previews?.indexAt(seconds)
    val picture = remember(c.previews, frame) {
        frame?.let { c.previews!!.jpeg(it) }?.let { BitmapFactory.decodeByteArray(it, 0, it.size)?.asImageBitmap() }
    }
    val card = 200.dp
    Column(
        Modifier.offset((width * fraction - card / 2).coerceIn(0.dp, (width - card).coerceAtLeast(0.dp)), if (picture == null) (-30).dp else (-144).dp).width(card),
        Arrangement.spacedBy(4.dp),
        Alignment.CenterHorizontally,
    ) {
        if (picture != null) {
            Image(
                picture,
                null,
                Modifier.fillMaxWidth().aspectRatio(16 / 9f).clip(RoundedCornerShape(8.dp)).border(1.dp, Color(0x3DFFFFFF), RoundedCornerShape(8.dp)),
                contentScale = ContentScale.Crop,
            )
        }
        Text(formatTime(seconds), Modifier.background(Color(0xCC000000), RoundedCornerShape(6.dp)).padding(8.dp, 3.dp))
    }
}

// Cards over the video

@Composable
private fun PlayerCard(modifier: Modifier, width: Dp, content: @Composable ColumnScope.() -> Unit) = Column(
    modifier.safeDrawingPadding().padding(16.dp).widthIn(max = width).background(Look.current.surface.copy(alpha = 0.96f), RoundedCornerShape(18.dp))
        .border(1.dp, Color(0x1FFFFFFF), RoundedCornerShape(18.dp)).verticalScroll(rememberScrollState()).padding(20.dp),
    Arrangement.spacedBy(10.dp),
    Alignment.CenterHorizontally,
    content,
)

@Composable
private fun BoxScope.UpNext(c: PlayerController, raised: Boolean) = PlayerCard(Modifier.align(Alignment.BottomEnd).padding(bottom = if (raised) 88.dp else 0.dp), 360.dp) {
    val next = c.nextItem ?: return@PlayerCard
    Text("Up next in ${c.upNextSecondsLeft}", Modifier.fillMaxWidth(), Look.current.accent, fontWeight = Bold)
    Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        NetImage(LocalUi.current.app.serverFor(next)?.imageURL(next.landscapePath, 240, 136), Modifier.width(120.dp).aspectRatio(16 / 9f).clip(RoundedCornerShape(6.dp)))
        Column(Modifier.weight(1f)) {
            Text(next.cardTitle, fontWeight = Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(next.cardSubtitle, color = Subtle, style = Small, maxLines = 2, overflow = TextOverflow.Ellipsis)
        }
    }
    Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(8.dp)) {
        PrimaryButton("Play Now", Icons.Rounded.PlayArrow, Modifier.focusNow(), onClick = c::playNext)
        SecondaryButton("Cancel", onClick = c::cancelUpNext)
    }
}

@Composable
private fun BoxScope.StillWatching(c: PlayerController) = PlayerCard(Modifier.align(Alignment.Center), 380.dp) {
    Icon(Icons.Rounded.Bedtime, null, Modifier.size(38.dp), Look.current.accent)
    Text("Still watching?", fontSize = 22.sp, fontWeight = Heavy)
    Text("Pausing in ${plural(c.stillWatchingLeft ?: 0, "second")} so you don't miss anything.", color = Subtle, textAlign = TextAlign.Center)
    PrimaryButton("I'm Still Here", Icons.Outlined.WbSunny, Modifier.focusNow(), onClick = c::noteActivity)
}

/** The last minutes of the sleep timer, while the sound fades: a quick way to keep going. */
@Composable
private fun BoxScope.FadingBanner(c: PlayerController) = Row(
    Modifier.align(Alignment.TopCenter).safeDrawingPadding().padding(top = 64.dp).background(Color(0x99000000), CircleShape).padding(16.dp, 6.dp),
    Arrangement.spacedBy(10.dp),
    Alignment.CenterVertically,
) {
    Icon(Icons.Rounded.NightsStay, null, Modifier.size(18.dp), Look.current.accent)
    Text("Pausing in ${formatTime(ceil(c.sleepTimer.remaining))}", maxLines = 1)
    SecondaryButton("+${SleepTimer.SNOOZE} min", onClick = c::snooze)
    if (screenWidth >= 500) SecondaryButton("Cancel", color = Color.Transparent, onClick = c.sleepTimer::cancel)
}

/** After the sleep timer paused playback. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun BoxScope.SleptCard(c: PlayerController) = PlayerCard(Modifier.align(Alignment.Center), 420.dp) {
    val doze = c.lastDoze
    Icon(Icons.Rounded.NightsStay, null, Modifier.size(38.dp), Look.current.accent)
    Text("Sleep well", fontSize = 22.sp, fontWeight = Heavy)
    Text(
        if (doze == null) "The sleep timer paused playback and saved your place."
        else "You seemed to doze off at ${formatTime(doze.position)}${doze.item.code?.let { " in $it" }.orEmpty()}. Pillowcast remembers where.",
        color = Subtle,
        textAlign = TextAlign.Center,
    )
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        PrimaryButton("Keep Watching", Icons.Rounded.PlayArrow, Modifier.focusNow(), onClick = c::play)
        SecondaryButton("+${SleepTimer.SNOOZE} min", Icons.Rounded.Snooze, onClick = c::snooze)
        if (doze != null) SecondaryButton("Back to Where I Dozed Off", Icons.Rounded.History, onClick = c::returnToDoze)
    }
}

@Composable
private fun BoxScope.ErrorCard(c: PlayerController, close: () -> Unit) = PlayerCard(Modifier.align(Alignment.Center), 420.dp) {
    Icon(Icons.Rounded.ErrorOutline, null, Modifier.size(38.dp), Offline)
    Text(c.errorMessage.orEmpty(), textAlign = TextAlign.Center)
    Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        if (c.canRetry) PrimaryButton("Try Again", Icons.Rounded.Refresh, Modifier.focusNow(), onClick = c::retry)
        SecondaryButton("Close", modifier = if (c.canRetry) Modifier else Modifier.focusNow(), onClick = close)
    }
}

// Panels

/** Menus open at the side, so the picture stays in view. */
@Composable
private fun BoxScope.SidePanel(content: @Composable ColumnScope.() -> Unit) = Column(
    Modifier.align(Alignment.CenterEnd).fillMaxHeight().widthIn(max = 400.dp).fillMaxWidth(0.92f).background(Look.current.surface.copy(alpha = 0.97f))
        .pointerInput(Unit) { detectTapGestures {} }.safeDrawingPadding().verticalScroll(rememberScrollState()).padding(12.dp, 16.dp).focusGroup(),
    content = content,
)

@Composable
private fun ColumnScope.PanelContent(panel: Panel, c: PlayerController, open: (Panel?) -> Unit) = when (panel) {
    Panel.SLEEP -> SleepPanel(c) { open(null) }
    Panel.TRACKS -> TracksPanel(c)
    Panel.SPEED -> SpeedPanel(c) { open(null) }
    Panel.MORE -> MorePanel(c, open)
    Panel.KEYS -> KeysPanel()
}

@Composable
private fun PanelTitle(text: String) = Text(text, Modifier.padding(horizontal = 8.dp), fontSize = 20.sp, fontWeight = Heavy)

@Composable
private fun PanelHeading(text: String) = SectionTitle(text, Modifier.padding(8.dp, 18.dp, 8.dp, 6.dp))

/** One of several: the first, or the chosen one, has a remote's focus when the panel opens. */
@Composable
private fun OptionRow(title: String, chosen: Boolean, subtitle: String? = null, focus: Boolean = chosen, onClick: () -> Unit) =
    ListRow(title, (if (focus) Modifier.focusNow() else Modifier).semantics { if (chosen) stateDescription = "Chosen" }, subtitle, onClick = onClick) {
        if (chosen) Icon(Icons.Rounded.Check, null, tint = Look.current.accent)
    }

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun SleepPanel(c: PlayerController, close: () -> Unit) {
    val timer = c.sleepTimer
    fun run(message: String, action: () -> Unit) {
        action()
        c.flash(message)
        close()
    }

    @Composable
    fun Option(command: SleepCommand, label: String, chosen: Boolean, focus: Boolean = false) =
        FilterChip(chosen, { run(command.confirmation) { command.apply(timer) } }, { Text(label) }, if (focus) Modifier.focusNow() else Modifier)

    PanelTitle(
        when (timer.mode) {
            SleepMode.OFF -> "Sleep timer"
            SleepMode.COUNTDOWN -> "Sleeping in ${timer.shortLabel}"
            SleepMode.END_OF_ITEM -> timer.endOfItemLabel
        },
    )
    Text(
        "Counts down only while the video plays." +
            if (timer.fadesOut) " The sound fades out over the last ${minutesText((SleepTimer.fadeDuration / 60).roundToInt())}." else "",
        Modifier.padding(8.dp, 4.dp),
        Subtle,
        style = Small,
    )
    if (timer.isActive) {
        FlowRow(Modifier.padding(8.dp), Arrangement.spacedBy(8.dp), Arrangement.spacedBy(8.dp)) {
            if (timer.mode == SleepMode.COUNTDOWN) {
                SecondaryButton("+${SleepTimer.SNOOZE} Minutes", modifier = Modifier.focusNow()) { run("Added ${SleepTimer.SNOOZE} minutes") { timer.extend(SleepTimer.SNOOZE) } }
            }
            SecondaryButton("Turn Off", Icons.Rounded.Close) { run("Sleep timer off", timer::cancel) }
        }
    }
    PanelHeading("Sleep in")
    FlowRow(Modifier.padding(horizontal = 8.dp), Arrangement.spacedBy(8.dp)) {
        SleepTimer.presets.forEachIndexed { i, m ->
            Option(SleepCommand.Minutes(m), minutesText(m), timer.mode == SleepMode.COUNTDOWN && timer.chosenMinutes == m, focus = !timer.isActive && i == 0)
        }
    }
    PanelHeading("Or stop")
    FlowRow(Modifier.padding(horizontal = 8.dp), Arrangement.spacedBy(8.dp)) {
        for (n in if (c.item?.type == "episode" || c.isSleepMix) 0..3 else 0..0) {
            Option(
                SleepCommand.AfterEpisodes(n),
                if (n == 0) "When this video ends" else "After ${plural(n, "more episode")}",
                timer.mode == SleepMode.END_OF_ITEM && timer.itemsLeft == n,
            )
        }
    }
}

@Composable
private fun TracksPanel(c: PlayerController) {
    PanelTitle("Audio and subtitles")
    PanelHeading("Audio")
    if (c.audioStreams.isEmpty()) ListRow("This video has no sound.")
    for (s in c.audioStreams) OptionRow(s.label, s.id == c.selectedAudio) { c.selectAudio(s.id) }
    PanelHeading("Subtitles")
    OptionRow("Off", c.selectedSubtitle == null, focus = c.audioStreams.isEmpty()) { c.selectSubtitle(null) }
    for (s in c.subtitleStreams) OptionRow(s.label, s.id == c.selectedSubtitle, if (s.forced) "Forced" else null, focus = false) { c.selectSubtitle(s.id) }
}

private fun speedLabel(speed: Float) = "${if (speed % 1 == 0f) "${speed.toInt()}" else "$speed"}×"

@Composable
private fun SpeedPanel(c: PlayerController, close: () -> Unit) {
    PanelTitle("Speed")
    for (s in PlayerController.speeds) {
        OptionRow(if (s == 1f) "Normal" else speedLabel(s), s == c.speed) {
            c.chooseSpeed(s)
            close()
        }
    }
}

@Composable
private fun MorePanel(c: PlayerController, open: (Panel?) -> Unit) {
    val isTV = LocalUi.current.isTV
    PanelTitle("More")
    ToggleRow(
        "Dim screen",
        c.isScreenDimmed,
        Modifier.focusNow(),
        "The picture goes dark while the sound plays on",
        Icons.Outlined.Brightness2,
    ) {
        c.toggleScreenDimmed()
        open(null)
    }
    ToggleRow(
        "Private viewing",
        c.isPrivate,
        subtitle = "Don't change watch history or Continue Watching",
        icon = Icons.Outlined.VisibilityOff,
        enabled = !c.isSleepMix,
    ) { c.togglePrivate() }
    if (c.isSleepMix && c.item?.type == "episode") {
        ListRow("Never play this episode in the mix", subtitle = "Skips to another one", icon = Icons.Rounded.Block, onClick = {
            open(null)
            c.neverPlayInMix()
        })
    }
    ToggleRow("Play the next episode automatically", Prefs.bool(Prefs.AUTOPLAY), icon = Icons.AutoMirrored.Rounded.PlaylistPlay) { Prefs.set(Prefs.AUTOPLAY, it) }
    ToggleRow("Bedtime look", Prefs.bool(Prefs.BEDTIME_LOOK), subtitle = "Dim and warm the picture as the sleep timer ends", icon = Icons.Rounded.WbTwilight) {
        Prefs.set(Prefs.BEDTIME_LOOK, it)
    }
    ListRow("Speed", subtitle = speedLabel(c.speed), icon = Icons.Rounded.Speed, onClick = { open(Panel.SPEED) })
    if (c.lastDoze != null) {
        ListRow("Back to where I dozed off", icon = Icons.Rounded.History, onClick = {
            open(null)
            c.returnToDoze()
        })
    }
    if (!isTV) ListRow("Keyboard shortcuts", icon = Icons.Rounded.Keyboard, onClick = { open(Panel.KEYS) })
}

@Composable
private fun KeysPanel() {
    PanelTitle("Keyboard shortcuts")
    val keys = listOf(
        "Space or K" to "Play or pause",
        "← / →  or  J / L" to "Back 10 / forward 30 seconds",
        "N" to "Next episode",
        "S" to "Skip the intro or credits",
        "[ / ] / \\" to "Slower / faster / normal speed",
        "T" to "Sleep timer",
        "Z" to "Snooze: 15 more minutes",
        "D" to "Dim the screen; the sound plays on",
        "Ctrl+Shift+P" to "Private viewing",
        "Esc" to "Close the player",
        "?" to "This list",
    )
    for ((key, action) in keys) {
        Column(Modifier.padding(8.dp, 6.dp)) {
            Text(key, fontFamily = FontFamily.Monospace, fontWeight = FontWeight.SemiBold)
            Text(action, color = Subtle, style = Small)
        }
    }
}
