package app.pillowcast.pillowcast

import android.app.Application
import android.app.PictureInPictureParams
import android.app.UiModeManager
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.os.Build
import android.os.Bundle
import android.util.Rational
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.core.net.toUri
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.lifecycle.lifecycleScope
import app.pillowcast.pillowcast.core.KeystoreSecrets
import app.pillowcast.pillowcast.core.PlexIdentity
import app.pillowcast.pillowcast.core.Prefs
import app.pillowcast.pillowcast.core.SecretStore
import app.pillowcast.pillowcast.core.SleepJournal
import app.pillowcast.pillowcast.core.SleepMix
import app.pillowcast.pillowcast.core.SleepStats
import app.pillowcast.pillowcast.core.Updater
import app.pillowcast.pillowcast.player.BackgroundPlayback
import app.pillowcast.pillowcast.player.ExoEngine
import app.pillowcast.pillowcast.player.Idle
import app.pillowcast.pillowcast.player.PlayerController
import app.pillowcast.pillowcast.player.PlayerScreen
import app.pillowcast.pillowcast.player.clock
import app.pillowcast.pillowcast.ui.DialogHost
import app.pillowcast.pillowcast.ui.LocalUi
import app.pillowcast.pillowcast.ui.PillowcastTheme
import app.pillowcast.pillowcast.ui.Shell
import app.pillowcast.pillowcast.ui.SignInScreen
import app.pillowcast.pillowcast.ui.Ui
import coil3.ImageLoader
import coil3.SingletonImageLoader
import coil3.request.crossfade
import kotlinx.coroutines.CoroutineExceptionHandler
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch

/** Lives as long as the app does, so playback and sign-in outlast the screen. */
class PillowcastApp : Application(), SingletonImageLoader.Factory {
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    lateinit var ui: Ui
        private set

    /** Replaced by tests, which mustn't touch the real sign-in. */
    var secrets: SecretStore? = null
    var browse: (String) -> Unit = ::openBrowser

    override fun onCreate() {
        super.onCreate()
        Prefs.load(this)
        SleepJournal.load()
        SleepStats.load()
        SleepMix.load()
        PlexIdentity.version = BuildConfig.VERSION_NAME
        PlexIdentity.deviceKind = if (isTV) "TV" else if (resources.configuration.smallestScreenWidthDp >= 600) "Tablet" else "Phone"
        start()
    }

    fun start() {
        val app = AppModel(
            scope,
            secrets ?: KeystoreSecrets(this),
            newPlayer = { PlayerController(it, ExoEngine(this, Prefs.bool(Prefs.HARDWARE_VIDEO)), isTV) },
            openBrowser = { browse(it) },
        )
        ui = Ui(app, Updater(this, BuildConfig.VERSION_NAME), isTV)
        if (secrets == null) ui.updater.start(scope)
        app.bootstrap()
    }

    val isTV: Boolean
        get() = getSystemService(UiModeManager::class.java).currentModeType == Configuration.UI_MODE_TYPE_TELEVISION ||
            packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)

    private fun openBrowser(url: String) {
        try {
            startActivity(Intent(Intent.ACTION_VIEW, url.toUri()).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        } catch (_: ActivityNotFoundException) {
            ui.app.notice("There's no browser to open plex.tv. Copy the link instead.")
        }
    }

    override fun newImageLoader(context: Context) = ImageLoader.Builder(context).crossfade(true).build()
}

class MainActivity : ComponentActivity() {
    private val pillowcast get() = application as PillowcastApp
    private val ui get() = pillowcast.ui
    private val player get() = ui.app.player
    private var inPip by mutableStateOf(false)
    private var background: BackgroundPlayback? = null
    private var leftAt: Long? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        val dark = SystemBarStyle.dark(android.graphics.Color.TRANSPARENT)
        enableEdgeToEdge(dark, dark)
        super.onCreate(savedInstanceState)
        lifecycleScope.launch { snapshotFlow { player }.collectLatest(::playerChanged) }
        // Android opens the small window by itself on leaving, so it has to know beforehand whether to.
        if (pipSupported) lifecycleScope.launch { snapshotFlow(::pipParams).collect { runCatching { setPictureInPictureParams(it) } } }
        setContent { Root(ui, inPip, ::enterPip.takeIf { pipSupported }) }
        if (savedInstanceState == null) openLink(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        openLink(intent)
    }

    private fun openLink(intent: Intent) {
        intent.data?.takeIf { intent.action == Intent.ACTION_VIEW }?.let { ui.app.open(it.toString()) }
    }

    /** Any touch, key or remote button counts as someone being awake. */
    override fun onUserInteraction() = Idle.note()

    /** Follows the open player: the screen stays on, the bars hide, and leaving the app opens a small window. */
    private suspend fun playerChanged(c: PlayerController?) {
        background?.stop()
        background = if (c == null || ui.isTV) null else BackgroundPlayback(applicationContext, c, lifecycleScope)
        val bars = WindowCompat.getInsetsController(window, window.decorView)
        if (c == null) bars.show(WindowInsetsCompat.Type.systemBars()) else bars.hide(WindowInsetsCompat.Type.systemBars())
        bars.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        snapshotFlow { (c?.isPlaying == true || c?.isBuffering == true && c.errorMessage == null) to (c?.isScreenDimmed == true) }.collect { (busy, dimmed) ->
            if (busy && !(c!!.pausedBySleepTimer)) window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            else window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            window.attributes = window.attributes.apply {
                screenBrightness = if (dimmed && !ui.isTV) 0.01f else WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
            }
        }
    }

    override fun onStart() {
        super.onStart()
        player?.setVideoOutput(true)
        // The network can be another one by now, or still asleep.
        leftAt?.let { if (clock() - it > 60_000) ui.app.cameBack() }
        leftAt = null
    }

    override fun onStop() {
        super.onStop()
        leftAt = clock()
        if (isChangingConfigurations) return
        val c = player ?: return
        // Screen off or another app: keep the sound going, without the picture. Otherwise stop playing.
        if (background?.keepsPlaying == true) c.setVideoOutput(false) else c.pause()
    }

    override fun onDestroy() {
        background?.stop()
        if (isFinishing) ui.app.closePlayer()
        super.onDestroy()
    }

    // Picture in picture

    private val pipSupported
        get() = !ui.isTV && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)
    private val autoPip get() = player?.isPlaying == true && Prefs.bool(Prefs.AUTO_PIP)

    @androidx.annotation.RequiresApi(Build.VERSION_CODES.O)
    private fun pipParams(): PictureInPictureParams {
        val (width, height) = player?.videoSize ?: (16 to 9)
        // Android refuses shapes outside 1:2.39 to 2.39:1.
        val ratio = width.toDouble() / height
        val shape = if (ratio > 2.39) Rational(239, 100) else if (ratio < 1 / 2.39) Rational(100, 239) else Rational(width, height)
        return PictureInPictureParams.Builder().setAspectRatio(shape).apply {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) setAutoEnterEnabled(autoPip).setSeamlessResizeEnabled(true)
        }.build()
    }

    private fun enterPip() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) runCatching { enterPictureInPictureMode(pipParams()) }
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        // Android 12 and later go there by themselves.
        if (pipSupported && autoPip && Build.VERSION.SDK_INT < Build.VERSION_CODES.S) enterPip()
    }

    override fun onPictureInPictureModeChanged(isInPictureInPictureMode: Boolean, newConfig: Configuration) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        inPip = isInPictureInPictureMode
    }
}

@Composable
fun Root(ui: Ui, inPip: Boolean = false, enterPip: (() -> Unit)? = null) = CompositionLocalProvider(LocalUi provides ui) {
    PillowcastTheme {
        val app = ui.app
        val messages = remember { SnackbarHostState() }
        LaunchedEffect(messages) {
            snapshotFlow { app.notices.firstOrNull() }.collect { text ->
                if (text != null) {
                    messages.showSnackbar(text)
                    app.notices.remove(text)
                }
            }
        }
        Box(Modifier.fillMaxSize()) {
            val player = app.player
            when {
                player != null -> androidx.compose.runtime.key(player) { PlayerScreen(player, inPip, enterPip) }
                app.phase == Phase.READY -> Shell()
                else -> SignInScreen()
            }
            DialogHost()
            if (!inPip) SnackbarHost(messages, Modifier.align(Alignment.BottomCenter).navigationBarsPadding().padding(bottom = 72.dp))
        }
    }
}
