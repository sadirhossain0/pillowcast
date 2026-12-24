package app.pillowcast.pillowcast

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Shader
import android.view.inspector.WindowInspector
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasScrollToNodeAction
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isFocused
import androidx.compose.ui.test.isRoot
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.activity.ComponentActivity
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onLast
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.pressKey
import androidx.core.graphics.withTranslation
import androidx.test.platform.app.InstrumentationRegistry
import app.pillowcast.pillowcast.core.PlayRequest
import app.pillowcast.pillowcast.core.PlexItem
import app.pillowcast.pillowcast.core.Prefs
import app.pillowcast.pillowcast.core.SleepMix
import app.pillowcast.pillowcast.core.Updater
import app.pillowcast.pillowcast.ui.Look
import app.pillowcast.pillowcast.ui.Page
import app.pillowcast.pillowcast.ui.Ui
import coil3.ImageLoader
import coil3.SingletonImageLoader
import coil3.annotation.DelicateCoilApi
import coil3.request.allowHardware
import kotlinx.coroutines.test.StandardTestDispatcher
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.ExternalResource
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.ByteBuffer

/** Every screen, against the stand-in server. Pictures go to app/build/screenshots. */
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@OptIn(ExperimentalTestApi::class, DelicateCoilApi::class)
abstract class ScreenTest(private val device: String, private val isTV: Boolean = false) : PlexTest() {
    /** A TV has no touch screen. Set before the app opens. */
    @get:Rule(order = 0)
    val touch = object : ExternalResource() {
        override fun before() = InstrumentationRegistry.getInstrumentation().setInTouchMode(!isTV)
    }

    // The usual one resumes the screen's work on whichever thread finished it, so two could lay out the screen at once.
    @get:Rule(order = 1)
    val rule = createAndroidComposeRule<ComponentActivity>(StandardTestDispatcher())
    lateinit var ui: Ui

    @Before
    fun open() {
        fake.picture = ::artwork
        // Robolectric's decoder has to be used on this thread first, or it stops the whole test run.
        BitmapFactory.decodeByteArray(artwork("/100/thumb"), 0, artwork("/100/thumb").size).let { it.copyPixelsToBuffer(ByteBuffer.allocate(it.byteCount)) }
        // Pictures are drawn without a graphics chip here.
        SingletonImageLoader.setUnsafe(ImageLoader.Builder(context).allowHardware(false).build())
        ui = Ui(app, Updater(context, "1.0.0"), isTV)
        app.bootstrap()
        rule.setContent { Root(ui) }
    }

    private fun artwork(path: String): ByteArray {
        val hue = (Regex("""/(\d+)/""").find(path)?.groupValues?.get(1)?.toInt() ?: 0) * 47f % 360
        val poster = "thumb" in path && "/21" !in path || "composite" in path
        val image = Bitmap.createBitmap(if (poster) 300 else 640, if (poster) 450 else 360, Bitmap.Config.ARGB_8888)
        val colors = listOf(0.75f, 0.25f).map { android.graphics.Color.HSVToColor(floatArrayOf(hue, 0.6f, it)) }
        Canvas(image).drawPaint(Paint().apply { shader = LinearGradient(0f, 0f, 300f, 450f, colors[0], colors[1], Shader.TileMode.CLAMP) })
        return ByteArrayOutputStream().also { image.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()
    }

    override fun pass(ms: Long) {
        super.pass(ms)
        rule.mainClock.advanceTimeBy(ms)
    }

    fun settle() {
        repeat(12) {
            pass(100)
            Thread.sleep(8)
        }
    }

    fun shot(name: String) {
        settle()
        val windows = WindowInspector.getGlobalWindowViews()
        val image = Bitmap.createBitmap(windows[0].width, windows[0].height, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(image)
        rule.runOnUiThread {
            for ((i, view) in windows.withIndex()) {
                if (i > 0) canvas.drawColor(0x99000000.toInt())
                val at = IntArray(2).also(view::getLocationOnScreen)
                canvas.withTranslation(at[0].toFloat(), at[1].toFloat()) { view.draw(this) }
            }
        }
        File("build/screenshots").apply { mkdirs() }.resolve("$device-$name.png").outputStream().use { image.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }

    fun shows(matcher: SemanticsMatcher) = rule.onAllNodes(matcher).fetchSemanticsNodes(atLeastOneRootRequired = false).isNotEmpty()
    fun shows(text: String) = shows(hasText(text, substring = true) or hasContentDescription(text))
    fun see(text: String) = until("“$text” on the screen") { shows(text) }
    fun tap(text: String) {
        see(text)
        val node = rule.onAllNodes(hasText(text) or hasContentDescription(text)).onFirst()
        runCatching { node.performScrollTo() }
        settle()
        node.performClick()
        pass(100)
    }

    fun scrollTo(text: String) {
        rule.onAllNodes(hasScrollToNodeAction()).onFirst().performScrollToNode(hasText(text))
        settle()
    }

    fun press(key: Key) {
        rule.onAllNodes(isRoot()).onLast().performKeyInput { pressKey(key) }
        pass(100)
    }

    fun back() {
        rule.runOnUiThread { rule.activity.onBackPressedDispatcher.onBackPressed() }
        pass(100)
    }

    fun signInHere() {
        see("Sign in with Plex")
        shot("sign-in")
        app.signIn(tv = false)
        see("Set up bedtime")
        shot("bedtime-setup")
        tap("Start Go to Sleep with the screen dimmed")
        assertTrue(Prefs.bool(Prefs.GO_TO_SLEEP_DIMS))
        tap("Done")
        until("the setup closing") { ui.dialog == null }
        see("Continue Watching")
    }

    fun visit(page: Page, sign: String, name: String) {
        ui.goTo(page)
        see(sign)
        shot(name)
    }

    @Test
    fun `every page in every look`() {
        signInHere()
        SleepMix.toggle(PlexItem(ratingKey = "200", type = "show", title = "Sleepy Hollow Lane", serverID = FakePlex.MACHINE, thumb = "/library/metadata/200/thumb/1"))
        for (look in Look.entries) {
            Prefs.set(Prefs.LOOK, look.key)
            ui.goTo(Page.Home)
            // Changing the look leaves the list scrolled to where it was.
            val top = if (look == Look.SIDEBAR) "Continue Watching" else "More Info"
            until(top) { runCatching { scrollTo(top) }.isSuccess }
            if (look == Look.TOP_TEN) until("the Top 3") { runCatching { scrollTo("Your Top 3") }.isSuccess }
            if (look == Look.TOP_TEN) shot("home-topTen-row")
            rule.onAllNodes(hasScrollToNodeAction()).onFirst().performScrollToNode(hasText(top))
            shot("home-${look.key}")
        }
        Prefs.set(Prefs.LOOK, Look.SIDEBAR.key)
        visit(Page.Library(app.libraries[0]), "The Quiet Harbor", "library")
        tap("Collections")
        see("No collections in this library.")
        visit(Page.Playlists, "Wind Down", "playlists")
        visit(Page.Libraries, "TV Shows", "libraries")
        visit(Page.Mix, "Start the Sleep Mix", "sleep-mix")
        visit(Page.Search, "Movies, shows and episodes", "search-empty")
        rule.onAllNodes(hasSetTextAction()).onFirst().performTextInput("quiet")
        see("The Quiet Harbor")
        shot("search")
        visit(Page.Settings, "Streaming quality", "settings")
        for (section in listOf("GO TO SLEEP", "UPDATES")) {
            rule.onAllNodes(hasText(section)).onFirst().performScrollTo()
            shot("settings-${section.lowercase().replace(' ', '-')}")
        }
    }

    @Test
    fun `a show, its episodes, the cast, and managing it`() {
        signInHere()
        ui.open(waitFor { app.connectedServers[0].metadata("200") })
        see("Play Next Episode")
        shot("show")
        tap("Add to Sleep Mix")
        assertEquals("Sleepy Hollow Lane", SleepMix.shows.single().title)
        tap("Manage")
        see("Delete…")
        shot("manage")
        tap("Delete…")
        see("all 3 episode files")
        shot("delete")
        tap("Cancel")
        assertTrue(fake.deleted.isEmpty())
        // Dialogs you type in never settle in Robolectric: AppTest has them, on a real device.

        ui.push(Page.Detail(waitFor { app.connectedServers[0].children("200") }.single()))
        until("the episodes") { runCatching { scrollTo("2. Crickets") }.isSuccess }
        shot("season")
        ui.push(Page.Detail(waitFor { app.connectedServers[0].metadata("100") }))
        until("the cast") { runCatching { scrollTo("Ada Lune") }.isSuccess }
        shot("movie")
        rule.onAllNodes(hasContentDescription("Ada Lune")).onFirst().performClick()
        see("3 in your libraries")
        shot("person")

        ui.push(Page.ServerSettings(app.connectedServers[0]))
        see("Allow media deletion")
        shot("server-settings")
        rule.onAllNodes(hasText("Allow media deletion", substring = true)).onFirst().performClick()
        until("the change") { fake.prefs["allowMediaDeletion"] == "false" }
        while (ui.canGoBack()) ui.back(true)
        see("Continue Watching")
        ui.goTo(Page.Settings)
        tap("Switch Profile")
        see("Who's watching?")
        shot("profiles")
    }

    @Test
    fun `the player and its menus`() {
        signInHere()
        app.play(PlayRequest("212", FakePlex.MACHINE))
        until("playing") { app.player?.isPlaying == true && player.nextItem != null }
        see("Timeline")
        shot("player")
        player.pause() // The controls stay while it's paused.
        tap("Sleep timer")
        see("SLEEP IN")
        shot("player-sleep")
        tap("15 min")
        until("the timer") { player.sleepTimer.chosenMinutes == 15 }
        fun menu(name: String, sign: String, picture: String) {
            player.pause()
            if (!shows(name)) pass(500)
            tap(name)
            see(sign)
            shot(picture)
        }
        menu("Audio and subtitles", "SUBTITLES", "player-tracks")
        tap("English (SRT)")
        until("subtitles") { player.selectedSubtitle == 3 }
        back()
        menu("More", "Private viewing", "player-more")
        tap("Dim screen")
        assertTrue(player.isScreenDimmed)
        player.toggleScreenDimmed()

        player.play()
        player.seek(38.0)
        engine.end()
        see("Up next in")
        shot("player-up-next")
        tap("Cancel")
        player.playNext()
        until("episode 3") { player.item?.ratingKey == "213" && player.isPlaying }
        player.sleepTimer.start(1)
        pass(2000)
        see("Pausing in")
        shot("player-fading")
        player.seek(0.0)
        until("the timer's end", step = 250) {
            if (player.currentTime > 30) player.seek(0.0)
            player.pausedBySleepTimer
        }
        see("Sleep well")
        shot("player-slept")
        tap("Keep Watching")
        until("playing") { player.isPlaying }
        app.closePlayer()
        see("Continue Watching")
    }

}

@Config(qualifiers = "w411dp-h891dp-xhdpi")
class PhoneTest : ScreenTest("phone")

@Config(qualifiers = "w1180dp-h820dp-land-hdpi")
class TabletTest : ScreenTest("tablet")

@Config(qualifiers = "w960dp-h540dp-land-television-xhdpi")
class TVTest : ScreenTest("tv", isTV = true) {
    @Test
    fun `getting around with a remote`() {
        signInHere()
        until("something focused") { shows(isFocused()) }
        assertTrue("Continue Watching has the focus first", shows(isFocused() and hasContentDescription("Sleepy Hollow Lane")))
        press(Key.DirectionDown)
        shot("remote-down")
        press(Key.DirectionUp)
        press(Key.DirectionLeft)
        assertFalse("into the sidebar", shows(isFocused() and hasContentDescription("Sleepy Hollow Lane")))
        shot("remote-sidebar")
        press(Key.DirectionRight)
        assertTrue(shows(isFocused()))
    }
}
