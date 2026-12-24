package app.pillowcast.pillowcast

import android.app.Application
import android.content.Context
import android.os.Looper
import android.os.SystemClock
import app.pillowcast.pillowcast.core.PlexIdentity
import app.pillowcast.pillowcast.core.Prefs
import app.pillowcast.pillowcast.core.SecretStore
import app.pillowcast.pillowcast.core.SleepJournal
import app.pillowcast.pillowcast.core.SleepMix
import app.pillowcast.pillowcast.core.SleepStats
import app.pillowcast.pillowcast.player.Engine
import app.pillowcast.pillowcast.player.PlayerController
import app.pillowcast.pillowcast.player.Stream
import app.pillowcast.pillowcast.player.Subtitle
import app.pillowcast.pillowcast.player.clock
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.cancel
import org.junit.After
import org.junit.Assert.fail
import org.junit.Before
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import java.time.Duration

class MemorySecrets : SecretStore {
    val values = mutableMapOf<String, String>()
    override fun read(key: String) = values[key]
    override fun write(key: String, value: String) = values.set(key, value)
    override fun delete(key: String) {
        values.remove(key)
    }
}

/** Settings start fresh for every test. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [36], application = Application::class)
abstract class AppTest {
    val context: Context get() = RuntimeEnvironment.getApplication()

    @Before
    fun freshSettings() = reload()

    /** As after closing and reopening the app. */
    fun reload() {
        Prefs.load(context)
        SleepJournal.load()
        SleepStats.load()
        SleepMix.load()
    }
}

/** Plays nothing, but says what a player would. Moves on with the clock while playing. */
class FakeEngine : Engine {
    override var listener: Engine.Listener? = null
    val opened = mutableListOf<Stream>()
    var level = 1f
    var rate = 1f
    var hasVideo = true
    var chosen: Pair<Int?, Subtitle>? = null
    var released = false
    var playing = false
        private set

    /** When false, a stream that's opened never starts, as when the server doesn't answer. */
    var answers = true
    private var at = 0.0
    private var since = 0L

    override val position get() = if (playing && !buffering) at + (SystemClock.elapsedRealtime() - since) / 1000.0 else at
    private var buffering = true

    private fun settle(action: () -> Unit) {
        at = position
        since = SystemClock.elapsedRealtime()
        action()
    }

    override fun open(stream: Stream) {
        opened += stream
        settle { buffering = true }
        at = stream.startMs / 1000.0
        if (!answers) return
        settle {
            buffering = false
            playing = true
        }
        listener?.durationKnown(40.0)
        listener?.bufferingChanged(false)
        listener?.playingChanged(true)
    }

    override fun choose(audio: Int?, subtitle: Subtitle) {
        chosen = audio to subtitle
    }

    override fun play() {
        settle { playing = true }
        listener?.playingChanged(true)
    }

    override fun pause() {
        settle { playing = false }
        listener?.playingChanged(false)
    }

    override fun seek(seconds: Double) {
        at = seconds
        since = SystemClock.elapsedRealtime()
    }

    /** The stream stops arriving. */
    fun stall(silently: Boolean = false) {
        settle { buffering = true }
        if (!silently) listener?.bufferingChanged(true)
    }

    fun end() {
        settle { playing = false }
        listener?.ended()
        listener?.playingChanged(false)
    }

    override fun setSpeed(speed: Float) {
        rate = speed
    }

    override fun setVolume(volume: Float) {
        level = volume
    }

    override fun setVideoEnabled(on: Boolean) {
        hasVideo = on
    }

    override fun release() {
        released = true
    }
}

/** With a stand-in Plex server to sign in to. */
abstract class PlexTest : AppTest() {
    lateinit var fake: FakePlex
    lateinit var scope: CoroutineScope
    lateinit var app: AppModel
    val secrets = MemorySecrets()
    val opened = mutableListOf<String>()
    var engine = FakeEngine()
    val player get() = app.player!!

    @Before
    fun startServer() {
        fake = FakePlex()
        PlexIdentity.plexTv = fake.base
        PlexIdentity.appPlexTv = fake.base
        clock = SystemClock::elapsedRealtime
        scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
        app = newApp()
    }

    fun newApp() = AppModel(scope, secrets, { PlayerController(it, FakeEngine().also { e -> engine = e }, isTV = false) }, opened::add)

    @After
    fun stopServer() {
        app.closePlayer()
        scope.cancel()
        fake.close()
    }

    /** Lets this much time pass for the app, while the server's answers arrive in real time. */
    open fun pass(ms: Long) = shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(ms))

    /**
     * Gives up by the real clock only: the server answers in real time, and on a busy computer a minute of the app's
     * time can go by before it does. [step] is for waits of minutes.
     */
    fun until(what: String, step: Long = 50, done: () -> Boolean) {
        val end = System.nanoTime() + 30_000_000_000
        while (!done() && System.nanoTime() < end) {
            pass(step)
            Thread.sleep(2)
        }
        if (!done()) fail("Timed out waiting for $what.\n${app.phase} ${app.message}\n${fake.requests.takeLast(12).joinToString("\n")}")
    }

    /** Runs something that waits for the server. */
    fun <T> waitFor(work: suspend () -> T): T {
        val job = scope.async { runCatching { work() } }
        until("an answer") { job.isCompleted }
        @Suppress("OPT_IN_USAGE")
        return job.getCompleted().getOrThrow()
    }

    fun signIn() {
        app.signIn(tv = false)
        until("signing in") { app.phase == Phase.READY && app.profiles.isNotEmpty() }
    }
}
