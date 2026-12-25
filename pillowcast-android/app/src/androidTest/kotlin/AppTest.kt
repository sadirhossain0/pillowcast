package app.pillowcast.pillowcast

import android.accessibilityservice.AccessibilityService
import android.content.Intent
import android.graphics.Bitmap
import android.os.Looper
import android.os.Process
import android.os.SystemClock
import android.util.Log
import android.view.KeyEvent
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasScrollToNodeAction
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isFocused
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onLast
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performTextReplacement
import androidx.core.net.toUri
import androidx.lifecycle.Lifecycle
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import app.pillowcast.pillowcast.core.PlexIdentity
import app.pillowcast.pillowcast.core.Prefs
import app.pillowcast.pillowcast.core.SecretStore
import app.pillowcast.pillowcast.core.SleepMode
import app.pillowcast.pillowcast.player.PlayerController
import app.pillowcast.pillowcast.player.clock
import app.pillowcast.pillowcast.ui.Page
import kotlinx.coroutines.test.StandardTestDispatcher
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import kotlin.concurrent.thread

/**
 * The whole app on a real device or emulator, against the stand-in Plex server: sign in, browse, manage, and play real
 * video, with the sleep timer, long pauses, a rotated screen and the screen off.
 */
@RunWith(AndroidJUnit4::class)
class AppTest {
    // The usual one resumes the screen's work on whichever thread finished it, so two could lay out the screen at once.
    @get:Rule
    val rule = createEmptyComposeRule(StandardTestDispatcher())

    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val pillowcast = instrumentation.targetContext.applicationContext as PillowcastApp
    private val ui get() = pillowcast.ui
    private val app get() = ui.app
    private val player: PlayerController get() = app.player!!
    private val fake = FakePlex()
    private lateinit var screen: ActivityScenario<MainActivity>

    /** A stuck test would otherwise wait for hours without a word: this writes down where everything is, and ends it. */
    private val watchdog = thread(start = false, isDaemon = true, name = "watchdog") {
        try {
            Thread.sleep(8 * 60_000)
        } catch (_: InterruptedException) {
            return@thread
        }
        repeat(4) { round ->
            for ((thread, stack) in Thread.getAllStackTraces()) {
                if (stack.isEmpty() || round > 0 && thread != Looper.getMainLooper().thread) continue
                Log.e("AppTestStuck", "$round ${thread.name}\n" + stack.take(45).joinToString("\n") { "    at $it" })
            }
            Thread.sleep(300)
        }
        Looper.getMainLooper().dump({ Log.e("AppTestStuck", it) }, "queue ")
        shot("stuck", draw = false)
        Process.killProcess(Process.myPid())
    }

    @Before
    fun open() {
        watchdog.start()
        // Android's own "Viewing full screen" would cover the pictures.
        instrumentation.uiAutomation.executeShellCommand("settings put secure immersive_mode_confirmations confirmed").close()
        PlexIdentity.plexTv = fake.base
        PlexIdentity.appPlexTv = fake.base
        instrumentation.runOnMainSync {
            pillowcast.secrets = object : SecretStore {
                private val values = mutableMapOf<String, String>()
                override fun read(key: String) = values[key]
                override fun write(key: String, value: String) = values.set(key, value)
                override fun delete(key: String) {
                    values.remove(key)
                }
            }
            // A browser would cover the app.
            pillowcast.browse = {}
            pillowcast.start()
        }
        screen = ActivityScenario.launch(MainActivity::class.java)
    }

    @After
    fun close() {
        watchdog.interrupt()
        clock = SystemClock::elapsedRealtime
        screen.close()
        fake.close()
    }

    private fun <T> onMain(work: () -> T): T {
        var result: Result<T>? = null
        instrumentation.runOnMainSync { result = runCatching(work) }
        return result!!.getOrThrow()
    }

    private fun until(what: String, seconds: Int = 40, done: () -> Boolean) {
        val end = SystemClock.elapsedRealtime() + seconds * 1000
        while (!onMain(done)) {
            if (SystemClock.elapsedRealtime() > end) {
                shot("failed-" + what.replace(Regex("[^A-Za-z0-9]+"), "-"))
                val c = app.player
                fail(
                    "Timed out waiting for $what.\n${app.phase} ${app.message}, ${ui.stack.map { it.page.key }}, dialog ${ui.dialog != null}\n" +
                        (c?.run { "${item?.ratingKey} at $currentTime of $duration, playing $isPlaying, buffering $isBuffering, error $errorMessage" } ?: "no player") +
                        "\n" + fake.requests.takeLast(15).joinToString("\n"),
                )
            }
            pass(100)
        }
    }

    /** The app only draws while the test moves its clock, so waiting moves it along with the real one. */
    private fun pass(ms: Long) {
        val end = SystemClock.elapsedRealtime() + ms
        var last = SystemClock.elapsedRealtime()
        while (last < end) {
            Thread.sleep(16)
            val now = SystemClock.elapsedRealtime()
            rule.mainClock.advanceTimeBy(now - last)
            last = now
        }
    }

    private fun shows(matcher: SemanticsMatcher) = rule.onAllNodes(matcher).fetchSemanticsNodes(atLeastOneRootRequired = false).isNotEmpty()
    private fun see(text: String) {
        val end = SystemClock.elapsedRealtime() + 30_000
        while (!shows(hasText(text, substring = true) or hasContentDescription(text))) {
            if (SystemClock.elapsedRealtime() > end) until("“$text” on the screen", 0) { false }
            pass(100)
        }
    }

    private fun tap(text: String) {
        see(text)
        val node = rule.onAllNodes(hasText(text) or hasContentDescription(text)).onFirst()
        runCatching { node.performScrollTo() }
        node.performClick()
    }

    private fun shot(name: String, draw: Boolean = true) {
        if (draw) pass(900)
        // Gradle copies this folder back: app/build/outputs/connected_android_test_additional_output.
        val folder = InstrumentationRegistry.getArguments().getString("additionalTestOutputDir") ?: return
        val image = instrumentation.uiAutomation.takeScreenshot() ?: return
        File(folder).apply { mkdirs() }.resolve("$name.png").outputStream().use { image.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }

    private fun link(url: String) = screen.onActivity {
        it.startActivity(Intent(Intent.ACTION_VIEW, url.toUri()).setPackage(it.packageName).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }

    private fun press(key: Int) = instrumentation.sendKeyDownUpSync(key)

    @Test
    fun signInBrowseManagePlayAndFallAsleep() {
        // A TV's button is a remote's, so this signs in without pressing it.
        see("Sign in with Plex")
        shot("01-sign-in")
        onMain { app.signIn(tv = ui.isTV) }
        see("Set up bedtime")
        shot("02-bedtime-setup")
        tap("Start Go to Sleep with the screen dimmed")
        assertTrue(Prefs.bool(Prefs.GO_TO_SLEEP_DIMS))
        tap("Done")
        see("Continue Watching")
        if (ui.isTV) {
            until("the first card focused") { ui.current.focused?.startsWith("continue/") == true }
            assertTrue(shows(isFocused()))
        }
        shot("03-home")

        // A show, and managing it as the server's owner
        rule.onAllNodes(hasScrollToNodeAction()).onFirst().performScrollToNode(hasText("Recently Added TV"))
        // Continue Watching has a card with this name too, which can linger outside the screen.
        val cards = rule.onAllNodes(hasContentDescription("Sleepy Hollow Lane"))
        val height = onMain { pillowcast.resources.displayMetrics.heightPixels }
        val spots = cards.fetchSemanticsNodes().map { it.boundsInRoot }
        val visible = spots.indexOfLast { it.height > 0 && it.center.y in 0f..height.toFloat() }
        assertTrue("No card on the screen: $spots", visible >= 0)
        cards[visible].performClick()
        see("Play Next Episode")
        shot("04-show")
        tap("Manage")
        tap("Delete…")
        see("all 3 episode files")
        tap("Cancel")
        assertTrue(fake.deleted.isEmpty())
        tap("Manage")
        tap("Edit Title and Summary")
        see("The file on disk keeps its name")
        rule.onAllNodes(hasSetTextAction()).onLast().performTextReplacement("Very quiet indeed.")
        shot("05-edit")
        tap("Save")
        until("the edit") { fake.edits["200"]?.second == "Very quiet indeed." && ui.dialog == null }

        onMain { ui.push(Page.ServerSettings(app.connectedServers[0])) }
        see("Allow media deletion")
        shot("06-server-settings")
        tap("Friendly name")
        rule.onAllNodes(hasSetTextAction()).onLast().performTextReplacement("Attic")
        rule.onAllNodes(hasText("Save")).onLast().performClick()
        until("the new name") { fake.prefs["FriendlyName"] == "Attic" }
        onMain { ui.back(true) }

        // Play: episode 2, from 0:12
        see("Play Next Episode")
        tap("Play Next Episode")
        until("episode 2 playing from where it was left") { app.player?.isPlaying == true && player.currentTime > 13 }
        assertEquals("212", player.item?.ratingKey)
        assertEquals(40.0, player.duration, 1.5)
        until("a position report") { fake.timelines.any { it["ratingKey"] == "212" && it["state"] == "playing" } }
        shot("07-player")

        // Pausing and skipping act at once
        onMain { player.pause() }
        until("the pause") { !player.isPlaying }
        val before = onMain { player.currentTime }
        tap("Back 10 seconds")
        until("the skip") { player.currentTime < before - 9 }

        // The sleep timer, from its panel and from links
        tap("Sleep timer")
        see("SLEEP IN")
        shot("08-sleep-timer")
        tap("15 min")
        until("a 15-minute timer") { player.sleepTimer.chosenMinutes == 15 }
        link("pillowcast://sleep?minutes=30")
        until("a 30-minute timer") { player.sleepTimer.chosenMinutes == 30 }
        link("pillowcast://toggle")
        until("a toggle link") { player.isPlaying && !player.isBuffering }

        // A long pause: Plex has dropped the stream by then
        onMain { player.pause() }
        val place = onMain { player.currentTime }
        val opened = fake.count("/library/parts/2120/file.mp4")
        clock = { SystemClock.elapsedRealtime() + 20 * 60_000 }
        onMain { player.play() }
        until("a new stream") { fake.count("/library/parts/2120/file.mp4") > opened }
        until("playing on") { player.isPlaying && player.currentTime > place + 0.5 }
        assertTrue(onMain { player.currentTime < place + 12 && player.errorMessage == null })

        // The server sleeps for a moment
        fake.asleep = true
        onMain { player.failed("lost", connection = true) }
        pass(4000)
        assertNull(onMain { player.errorMessage })
        fake.asleep = false
        val lost = onMain { player.currentTime }
        until("playing once the server is back") { player.isPlaying && !player.isBuffering && player.currentTime > lost + 0.5 }

        // A new screen, as when it's rotated, keeps playing
        screen.recreate()
        until("playing on after the screen was made again") { player.isPlaying && player.currentTime > lost + 1 }

        // The last minutes: the sound fades and the picture warms and dims
        onMain {
            player.seek(5.0)
            player.sleepTimer.start(1)
        }
        see("Pausing in")
        until("the bedtime look") { player.bedtimeLevel > 0.1f && player.isPlaying && player.currentTime in 6.0..20.0 }
        shot("09-fading")
        onMain { player.sleepTimer.cancel() }

        // Subtitles, over the video
        onMain { player.selectSubtitle(3) }
        until("subtitles") { player.selectedSubtitle == 3 && player.isPlaying && !player.isBuffering }
        pass(1500)
        shot("10-subtitles")

        // Up next
        onMain { player.seek(37.0) }
        until("the countdown") { player.upNextSecondsLeft != null }
        shot("11-up-next")
        assertTrue("212" in fake.scrobbled)
        if (ui.isTV) press(KeyEvent.KEYCODE_DPAD_CENTER) else tap("Play Now")
        until("episode 3") { player.item?.ratingKey == "213" && player.isPlaying && player.currentTime in 0.5..30.0 }

        if (!ui.isTV) {
            // With the screen off or another app open, the sound plays on
            until("the playback service") { PlaybackService.isRunning }
            onMain { Prefs.set(Prefs.AUTO_PIP, false) }
            pass(500)
            screen.moveToState(Lifecycle.State.CREATED)
            val left = onMain { player.currentTime }
            until("sound in the background") { player.isPlaying && player.currentTime > left + 2 }
            press(KeyEvent.KEYCODE_MEDIA_PAUSE)
            until("a pause from a headset") { !player.isPlaying }
            press(KeyEvent.KEYCODE_MEDIA_PLAY)
            until("playing from a headset") { player.isPlaying }
            screen.moveToState(Lifecycle.State.RESUMED)
            until("the picture back") { player.isPlaying && player.currentTime > left + 3 }

            // Leaving for the home screen makes it a small window, and a link brings it back
            onMain { Prefs.set(Prefs.AUTO_PIP, true) }
            pass(500)
            lateinit var window: MainActivity
            screen.onActivity { window = it }
            val full = onMain { window.window.decorView.width }
            repeat(3) {
                onMain { player.seek(5.0) }
                instrumentation.uiAutomation.performGlobalAction(AccessibilityService.GLOBAL_ACTION_HOME)
                // Android says it's there as soon as it begins to shrink, and loses track of it if it's sent back right then.
                until("the small window") { window.isInPictureInPictureMode && window.window.decorView.width < full && player.isPlaying }
                pass(2000)
                if (it == 0) shot("12-small-window")
                link("pillowcast://sleep?minutes=30")
                until("the whole screen") { !window.isInPictureInPictureMode && window.window.decorView.width == full && player.isPlaying }
                pass(1000)
            }
        }

        // Stop when this video ends
        link("pillowcast://sleep?end")
        until("the end-of-video timer") { player.sleepTimer.mode == SleepMode.END_OF_ITEM }
        onMain { player.seek(37.0) }
        until("stopping at the end") { !player.isPlaying && player.sleepTimer.mode == SleepMode.OFF }
        pass(2000)
        assertEquals("213", player.item?.ratingKey)
        assertNull(player.upNextSecondsLeft)
        see("Sleep well")
        shot("13-sleep-well")

        onMain { app.closePlayer() }
        until("the playback service stopping") { !PlaybackService.isRunning }
        until("episode 3 watched") { "213" in fake.scrobbled }
        see("Play Next Episode")
    }
}
