package app.pillowcast.pillowcast.player

import android.os.SystemClock
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.pillowcast.pillowcast.AppModel
import app.pillowcast.pillowcast.core.AutoSkip
import app.pillowcast.pillowcast.core.DozeRecord
import app.pillowcast.pillowcast.core.JournalItem
import app.pillowcast.pillowcast.core.MixShow
import app.pillowcast.pillowcast.core.PlayRequest
import app.pillowcast.pillowcast.core.PlexItem
import app.pillowcast.pillowcast.core.PlexMarker
import app.pillowcast.pillowcast.core.PlexServer
import app.pillowcast.pillowcast.core.Prefs
import app.pillowcast.pillowcast.core.PreviewThumbnails
import app.pillowcast.pillowcast.core.Recovery
import app.pillowcast.pillowcast.core.SleepJournal
import app.pillowcast.pillowcast.core.SleepMix
import app.pillowcast.pillowcast.core.SleepMode
import app.pillowcast.pillowcast.core.SleepStats
import app.pillowcast.pillowcast.core.SleepTimer
import app.pillowcast.pillowcast.core.SleptThroughMode
import app.pillowcast.pillowcast.core.StallWatch
import app.pillowcast.pillowcast.core.StillWatching
import app.pillowcast.pillowcast.core.StreamQuality
import app.pillowcast.pillowcast.core.autoSkipAction
import app.pillowcast.pillowcast.core.endedEarly
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.job
import kotlinx.coroutines.launch
import java.util.UUID
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min

/** Time since the phone or TV started, sleep included. Tests replace it. */
var clock: () -> Long = SystemClock::elapsedRealtime

/** The last time anyone touched Pillowcast: a tap, a key, a TV remote, a lock screen button. */
object Idle {
    private var last = 0L
    fun note() {
        last = clock()
    }

    val seconds get() = (clock() - last) / 1000.0
}

/** Plays one video at a time from Plex, with the sleep timer and everything around falling asleep. */
class PlayerController(private val app: AppModel, val engine: Engine, private val isTV: Boolean) : Engine.Listener {
    companion object {
        val speeds = listOf(0.5f, 0.75f, 1f, 1.25f, 1.5f, 1.75f, 2f)

        /** Plex drops a stream nobody has read for a few minutes, so a long pause means opening it again. */
        const val RECONNECT_AFTER_PAUSE = 2 * 60_000L

        /** A gap this long between two ticks means the device was asleep. */
        private const val ASLEEP = 30_000L
    }

    private val scope = CoroutineScope(app.scope.coroutineContext + Job(app.scope.coroutineContext.job))
    val sleepTimer = SleepTimer()

    var item by mutableStateOf<PlexItem?>(null)
        private set
    var isPlaying by mutableStateOf(false)
        private set
    var isBuffering by mutableStateOf(true)
        private set

    /** Seconds. */
    var currentTime by mutableDoubleStateOf(0.0)
        private set
    var duration by mutableDoubleStateOf(0.0)
        private set
    var errorMessage by mutableStateOf<String?>(null)
        private set
    var videoSize by mutableStateOf(16 to 9)
        private set
    var isTranscoding = false
        private set

    var selectedAudio by mutableStateOf<Int?>(null)
        private set
    var selectedSubtitle by mutableStateOf<Int?>(null)
        private set
    val audioStreams get() = item?.part?.audioStreams.orEmpty()
    val subtitleStreams get() = item?.part?.subtitleStreams.orEmpty()

    var nextItem by mutableStateOf<PlexItem?>(null)
        private set
    var upNextSecondsLeft by mutableStateOf<Int?>(null)
        private set
    var pausedBySleepTimer by mutableStateOf(false)
        private set
    var activeMarker by mutableStateOf<PlexMarker?>(null)
        private set
    var speed by mutableFloatStateOf(1f)
        private set
    var previews by mutableStateOf<PreviewThumbnails?>(null)
        private set

    /** Nothing is reported to the server: watch history and Continue Watching stay as they were. */
    var isPrivate by mutableStateOf(false)
        private set
    var isSleepMix by mutableStateOf(false)
        private set

    /** The one show being shuffled, or null for the Sleep Mix list. */
    private var shuffled: MixShow? = null
    val mixLabel get() = if (shuffled == null) "Sleep Mix" else "Shuffle"

    /** The screen goes dark while the sound plays on. */
    var isScreenDimmed by mutableStateOf(false)
        private set

    /** Seconds left before "Still watching?" pauses; null when not asking. */
    var stillWatchingLeft by mutableStateOf<Int?>(null)
        private set

    /** Where you were last awake, when the timer stopped playback with nobody around. */
    var lastDoze by mutableStateOf<DozeRecord?>(null)
        private set

    /** A short message over the video. */
    var toast by mutableStateOf<String?>(null)
        private set

    /** 0…1: how dim and warm the bedtime look makes the picture. */
    var bedtimeLevel by mutableFloatStateOf(0f)
        private set
    var isScrubbing = false

    val title get() = item?.let { if (it.type == "episode") it.grandparentTitle ?: it.title else it.title }.orEmpty()
    val subtitle
        get() = item?.let {
            if (it.type == "episode") listOfNotNull(it.episodeCode, it.title).joinToString(" — ") else it.year?.toString()
        }.orEmpty()

    private var closed = false
    private var server: PlexServer? = null
    private var session = UUID.randomUUID().toString()
    private var forceTranscode = false
    private var startedFrom = 0.0

    /** When this stream was paused; null while it plays, and until it first has. */
    private var pausedAt: Long? = null
    private var streamLost = false
    private val stall = StallWatch()
    private var lastPosition = 0.0

    /** You, Android or the sleep timer paused it, rather than the stream stopping. */
    private var pauseRequested = false

    /** This stream has played, so if it fails, it's the connection and not the file. */
    private var hasPlayed = false
    private val recovery = Recovery()
    private var recoveryJob: Job? = null
    private var earlyEnd: Double? = null
    private var lastTick = clock()
    private var lastReport = 0L
    private var upNextJob: Job? = null
    private var toastJob: Job? = null
    private val autoSkipped = mutableSetOf<Int>()
    private var playlistKey: String? = null
    private var timerFade = 1.0
    private var idleFade = 1.0
    private var stillWatchingDeadline: Long? = null
    private var awakeItem: PlexItem? = null
    private var awakePosition = 0.0
    private val startedWhileIdle = mutableListOf<PlexItem>()

    /** No position reports for this item until you press play: it played on while you slept. */
    private var quietKey: String? = null
    private val mixEpisodes = mutableMapOf<String, List<PlexItem>>()
    private val mixRecent = ArrayDeque<String>()
    private var endedAt = -1000L

    /** When this night's watching began, or the sleep timer was last set: for [SleepStats]. */
    private var bedtimeStart = System.currentTimeMillis()

    init {
        engine.listener = this
        sleepTimer.onTick = ::sleepTick
        sleepTimer.onFire = ::sleepTimerFired
        sleepTimer.onStart = ::sleepTimerStarted
        Idle.note()
        scope.launch {
            while (isActive) {
                delay(500)
                tick()
            }
        }
    }

    // Loading

    fun load(request: PlayRequest) {
        isPrivate = request.isPrivate
        request.sleep?.apply(sleepTimer)
        if (request.startDimmed) toggleScreenDimmed()
        if (request.sleepMix || request.shuffleShow != null) {
            shuffled = request.shuffleShow
            isSleepMix = true
            isPrivate = true
            scope.launch { startSleepMix() }
            return
        }
        val target = app.serverById(request.serverID) ?: return fail("Pillowcast isn't connected to a Plex server.")
        playlistKey = request.playlistKey
        open(target, request.ratingKey) { request.startAt ?: if (request.resume) (it.viewOffset ?: 0) / 1000.0 else 0.0 }
    }

    private fun open(target: PlexServer, ratingKey: String, from: (PlexItem) -> Double) {
        isBuffering = true
        errorMessage = null
        scope.launch {
            val full = runCatching { target.metadata(ratingKey) }.getOrElse { return@launch fail(it.message ?: "This video couldn't be opened.") }
            begin(full, from(full), target)
        }
    }

    private fun begin(new: PlexItem, resumeAt: Double, on: PlexServer) {
        finishSession()
        stopRecovery()
        earlyEnd = null
        quietKey = null
        server = on
        item = new
        errorMessage = null
        activeMarker = null
        previews = null
        autoSkipped.clear()
        forceTranscode = false
        selectedAudio = (audioStreams.firstOrNull { it.selected } ?: audioStreams.firstOrNull { it.isDefault } ?: audioStreams.firstOrNull())?.id
        val hidden = sleepTimer.isActive && Prefs.bool(Prefs.HIDE_SUBTITLES)
        selectedSubtitle = if (hidden) null else subtitleStreams.firstOrNull { it.selected }?.id
        duration = (new.duration ?: new.media.firstOrNull()?.duration ?: 0) / 1000.0
        currentTime = resumeAt
        // Started by hand, you're awake; started by autoplay with nobody around, maybe not.
        if (Idle.seconds < 10) noteAwake() else startedWhileIdle += new
        startStream()
        scope.launch { loadNextItem(new) }
        scope.launch { loadPreviews(new) }
    }

    private suspend fun loadPreviews(of: PlexItem) {
        val part = of.part?.takeIf { it.hasPreviewThumbnails } ?: return
        val found = runCatching { server?.previewThumbnails(part.id)?.let(PreviewThumbnails::parse) }.getOrNull()
        if (item?.id == of.id) previews = found
    }

    private fun startStream() {
        val server = server ?: return
        val current = item ?: return
        session = UUID.randomUUID().toString()
        val direct = current.part?.let(server::directPlayURL)
        val quality = StreamQuality.current
        // The transcoder is only for a lower quality, or a file this device can't play.
        isTranscoding = direct == null || quality != StreamQuality.ORIGINAL || forceTranscode
        isBuffering = true
        pausedAt = null
        streamLost = false
        pauseRequested = false
        hasPlayed = false
        stall.reset()
        startedFrom = if (currentTime > 3) currentTime else 0.0
        engine.open(
            Stream(
                url = if (isTranscoding) server.transcodeURL(current.ratingKey, session, quality) else direct!!,
                headers = server.streamHeaders(session),
                startMs = (startedFrom * 1000).toLong(),
                audio = audioIndex(),
                subtitle = subtitleChoice(),
            ),
        )
        engine.setSpeed(speed)
        applyVolume()
    }

    private fun fail(message: String) {
        isBuffering = false
        errorMessage = message
    }

    // Tracks

    /** The server puts the chosen sound in a transcoded stream by itself. */
    private fun audioIndex() = if (isTranscoding) null else audioStreams.indexOfFirst { it.id == selectedAudio }.takeIf { it >= 0 }

    private fun subtitleChoice(): Subtitle {
        val chosen = subtitleStreams.firstOrNull { it.id == selectedSubtitle } ?: return Subtitle.Off
        return when {
            isTranscoding -> Subtitle.Inside(0)
            chosen.isExternal -> server?.let { Subtitle.File(it.url(chosen.key!!, includeToken = true), chosen.codec, chosen.languageCode) } ?: Subtitle.Off
            else -> Subtitle.Inside(subtitleStreams.filter { !it.isExternal }.indexOf(chosen))
        }
    }

    fun selectAudio(id: Int) {
        if (id == selectedAudio) return
        selectedAudio = id
        saveTracks(audio = id)
        if (isTranscoding) restartStream() else engine.choose(audioIndex(), subtitleChoice())
    }

    /** null turns subtitles off. */
    fun selectSubtitle(id: Int?) {
        if (id == selectedSubtitle) return
        selectedSubtitle = id
        saveTracks(subtitle = id ?: 0)
        // A subtitle file has to be opened together with the video.
        if (isTranscoding || subtitleChoice() is Subtitle.File) restartStream() else engine.choose(audioIndex(), subtitleChoice())
    }

    private var savingTracks: Job? = null
    private fun saveTracks(audio: Int? = null, subtitle: Int? = null) {
        val part = item?.part ?: return
        val server = server ?: return
        if (isPrivate) return
        savingTracks = app.scope.launch { runCatching { server.selectStreams(part.id, audio, subtitle) } }
    }

    private fun restartStream() {
        val old = server.takeIf { isTranscoding }
        val oldSession = session
        val wasPaused = pauseRequested
        val current = item?.id
        scope.launch {
            // The transcoder reads the choice from the server, so it has to be saved first.
            if (isTranscoding) savingTracks?.join()
            if (item?.id != current) return@launch
            startStream()
            if (wasPaused) pause()
        }
        if (old != null) app.scope.launch { old.stopTranscode(oldSession) }
    }

    // Recovering a lost stream

    /** A fresh stream from the server, from the same place. */
    private fun reconnect() {
        val lost = server ?: return
        if (item == null) return
        val wait = recovery.next(clock())
        if (wait == null) {
            stopRecovery()
            return fail("The connection to your Plex server was lost, and it isn't answering.")
        }
        errorMessage = null
        isBuffering = true
        pausedAt = null
        streamLost = false
        pauseRequested = false
        stall.reset()
        recoveryJob?.cancel()
        recoveryJob = scope.launch {
            delay(wait)
            // Its address can have changed, on another network for example.
            val found = app.freshServer(lost.machineID)
            if (found != null) {
                server = found
                // The server answers but the file doesn't play: let Plex convert it.
                if (recovery.openedInVain()) forceTranscode = true
                startStream()
                delay(30_000)
            }
            if (recovery.isActive) scope.launch { reconnect() }
        }
    }

    private fun stopRecovery() {
        recoveryJob?.cancel()
        recovery.stop()
    }

    /** The error card's button. */
    fun retry() {
        stopRecovery()
        reconnect()
    }

    val canRetry get() = item != null

    /**
     * The phone or TV was asleep: the stream is gone, but not your place. It waits for you to press play, rather
     * than starting to talk in the dark.
     */
    private fun wokeFromSleep() {
        if (item == null || errorMessage != null) return
        // A phone plays on with its screen off, and can be slow to look at the clock.
        if (!isTV && isPlaying && !isBuffering) return
        if (isPlaying || recovery.isActive) pause()
        streamLost = true
    }

    // Engine.Listener

    override fun bufferingChanged(buffering: Boolean) {
        isBuffering = buffering
    }

    override fun durationKnown(seconds: Double) {
        if (seconds > 0 && (duration <= 0 || abs(seconds - duration) > 2)) duration = seconds
    }

    override fun videoSizeChanged(width: Int, height: Int) {
        if (width > 0 && height > 0) videoSize = width to height
    }

    override fun interrupted() {
        pauseRequested = true
    }

    override fun unsupported() {
        if (isTranscoding) return
        forceTranscode = true
        startStream()
    }

    override fun failed(message: String, connection: Boolean) {
        when {
            closed -> {}
            // Lost while paused: play() opens it again, rather than it starting up by itself.
            pauseRequested -> streamLost = true
            recovery.isActive || hasPlayed || connection -> reconnect()
            !isTranscoding -> unsupported()
            else -> fail("This video couldn't be played ($message).")
        }
    }

    override fun ended() {
        when {
            recovery.isActive -> {}
            pauseRequested -> streamLost = true
            item != null && endedEarly(currentTime, duration, earlyEnd) -> {
                earlyEnd = currentTime
                reconnect()
            }
            else -> itemEnded()
        }
    }

    override fun playingChanged(playing: Boolean) {
        if (playing == isPlaying) return
        isPlaying = playing
        pausedAt = if (playing) null else clock()
        if (playing) {
            pausedBySleepTimer = false
            timerFade = fadeFor(sleepTimer.remaining)
            applyVolume()
        } else {
            endStillWatching()
        }
        updateBedtimeLook()
        // At the end it has already been reported as stopped.
        if (playing || clock() - endedAt > 500) report(if (playing) "playing" else "paused")
    }

    // Time

    /** Twice a second. */
    fun tick() {
        val now = clock()
        val gap = now - lastTick
        lastTick = now
        if (closed) return
        if (gap > ASLEEP) wokeFromSleep()
        if (isPlaying) sleepTimer.advance(min(gap, 5000) / 1000.0)
        if (isScrubbing || recovery.isActive && pauseRequested) return
        val seconds = engine.position
        if (isPlaying && !isBuffering && seconds > startedFrom + 0.3) {
            hasPlayed = true
            if (recovery.isActive) {
                recoveryJob?.cancel()
                recovery.recovered(now)
            }
        }
        // A stream that has only just been lost says 0; your place is where it was.
        if (hasPlayed && !streamLost && !recovery.isActive && abs(seconds - currentTime) > 0.05) currentTime = seconds
        // The player can also get stuck without knowing: it says it's playing, but the picture stands still.
        val stuck = seconds == lastPosition
        lastPosition = seconds
        if (stall.update(isPlaying && (isBuffering || stuck) && !recovery.isActive, now)) return reconnect()
        updateMarker()
        if (isPlaying) {
            if (now - lastReport > 10_000) report("playing")
            watchForSleep()
        }
    }

    // Skip intro and credits

    private fun updateMarker() {
        val marker = item?.markers?.firstOrNull { currentTime >= it.start && currentTime < it.end - 0.5 }
        if (marker?.id != activeMarker?.id) activeMarker = marker
        if (marker == null || !isPlaying || marker.id in autoSkipped) return
        val action = autoSkipAction(
            marker,
            skipIntros = Prefs.bool(Prefs.AUTO_SKIP_INTRO),
            skipCredits = Prefs.bool(Prefs.AUTO_SKIP_CREDITS),
            skipGoesToNext = markerSkipsToNext,
            nextWouldPlay = Prefs.bool(Prefs.AUTOPLAY) || isSleepMix || sleepTimer.mode == SleepMode.END_OF_ITEM,
        )
        if (action == AutoSkip.NONE) return
        autoSkipped += marker.id
        if (action == AutoSkip.TO_MARKER_END) {
            activeMarker = null
            seek(marker.end)
        } else {
            skipMarker()
        }
    }

    /** True when skipping the credits should go straight to the next episode. */
    private val markerSkipsToNext: Boolean
        get() {
            val m = activeMarker ?: return false
            if (!m.isCredits || nextItem == null) return false
            if (sleepTimer.mode == SleepMode.END_OF_ITEM && sleepTimer.itemsLeft == 0) return false
            return m.isFinal || m.end >= duration - 3
        }

    val skipMarkerLabel
        get() = activeMarker?.let { if (markerSkipsToNext) "Next Episode" else if (it.isIntro) "Skip Intro" else "Skip Credits" }

    fun skipMarker() {
        val m = activeMarker ?: return
        val toNext = markerSkipsToNext
        activeMarker = null
        if (toNext) itemEnded(playNextNow = true) else seek(m.end)
    }

    // Reporting

    private fun report(state: String) {
        val server = server ?: return
        val current = item ?: return
        if (isPrivate || current.ratingKey == quietKey) return
        lastReport = clock()
        val time = (currentTime * 1000).toLong()
        val total = (duration * 1000).toLong()
        val session = session
        app.scope.launch { server.reportTimeline(current.ratingKey, state, time, total, session) }
    }

    private fun itemEnded(playNextNow: Boolean = false) {
        if (clock() - endedAt < 500) return
        endedAt = clock()
        val current = item
        val server = server
        if (current != null && server != null) {
            currentTime = duration
            report("stopped")
            if (!isPrivate && current.ratingKey != quietKey) app.scope.launch { runCatching { server.setWatched(current.ratingKey, true) } }
        }
        if (sleepTimer.mode == SleepMode.END_OF_ITEM) {
            // "After N more episodes" keeps going even with autoplay off.
            if (sleepTimer.itemEnded() || nextItem == null) {
                sleepTimer.cancel()
                return sleepTimerFired()
            }
        } else if (!playNextNow && !(Prefs.bool(Prefs.AUTOPLAY) || isSleepMix) || nextItem == null) {
            return
        }
        if (playNextNow) playNext() else startUpNext()
    }

    // Transport

    fun play() {
        // Just woken from sleep: notice that first, or the next tick would pause it again.
        tick()
        if (duration > 0 && currentTime >= duration - 1) seek(0.0)
        lastDoze?.let { doze ->
            // Back within five minutes: you weren't asleep after all.
            val saved = SleepJournal.records.firstOrNull { it.id == doze.id }
            if (pausedBySleepTimer && saved?.answered == false && System.currentTimeMillis() - doze.date < 5 * 60_000) {
                SleepJournal.remove(doze.id)
                lastDoze = null
            }
        }
        pausedBySleepTimer = false
        quietKey = null
        noteActivity()
        if (!recovery.isActive) {
            pauseRequested = false
            val paused = pausedAt
            when {
                errorMessage != null && item != null -> retry()
                streamLost || paused != null && clock() - paused > RECONNECT_AFTER_PAUSE -> reconnect()
                else -> engine.play()
            }
        }
        updateBedtimeLook()
    }

    fun pause() {
        pauseRequested = true
        if (pausedAt == null) pausedAt = clock()
        if (recovery.isActive) {
            // Stop trying; pressing play tries again.
            stopRecovery()
            streamLost = true
            isBuffering = false
        }
        engine.pause()
    }

    fun togglePlayPause() = if (isPlaying || recovery.isActive) pause() else play()

    /** One more stretch: adds to a running timer, or after the timer paused playback, plays on with a fresh one. */
    fun snooze() {
        if (sleepTimer.mode == SleepMode.COUNTDOWN) {
            sleepTimer.extend(SleepTimer.SNOOZE)
        } else {
            sleepTimer.start(SleepTimer.SNOOZE)
            if (!isPlaying) play()
        }
        flash("Sleep timer: ${SleepTimer.SNOOZE} more minutes")
    }

    fun toggleScreenDimmed() {
        isScreenDimmed = !isScreenDimmed
        flash(
            when {
                !isScreenDimmed -> "Picture back on"
                isTV -> "Screen dimmed. Press OK, then the moon, to bring the picture back."
                else -> "Screen dimmed. Tap the moon to bring the picture back."
            },
        )
    }

    fun skip(seconds: Int) = seek(currentTime + seconds)

    fun seek(seconds: Double) {
        // Back to the ending, or to the start again: you're not done with this one.
        cancelUpNext()
        currentTime = seconds.coerceIn(0.0, if (duration > 1) duration - 1 else max(seconds, 0.0))
        startedFrom = currentTime
        engine.seek(currentTime)
        report(if (isPlaying) "playing" else "paused")
    }

    fun chooseSpeed(value: Float) {
        speed = value
        engine.setSpeed(value)
    }

    /** False while the app is in the background with the screen off. */
    fun setVideoOutput(on: Boolean) = engine.setVideoEnabled(on)

    private fun applyVolume() = engine.setVolume(min(timerFade, idleFade).toFloat())

    // Up next

    private suspend fun loadNextItem(current: PlexItem) {
        nextItem = null
        val server = server ?: return
        val found = runCatching {
            when {
                isSleepMix -> nextMixEpisode(current.id)
                playlistKey != null -> server.playlistItems(playlistKey!!).let { all ->
                    val i = all.indexOfFirst { it.ratingKey == current.ratingKey }
                    if (i < 0) null else all.drop(i + 1).firstOrNull { it.isPlayable }
                }
                current.type == "episode" && current.grandparentRatingKey != null -> server.allLeaves(current.grandparentRatingKey).let { all ->
                    val i = all.indexOfFirst { it.ratingKey == current.ratingKey }
                    if (i < 0) null else all.getOrNull(i + 1)
                }
                else -> null
            }
        }.getOrNull()
        if (item?.id == current.id) nextItem = found
    }

    private fun startUpNext() {
        upNextJob?.cancel()
        upNextJob = scope.launch {
            for (left in 10 downTo 1) {
                upNextSecondsLeft = left
                delay(1000)
            }
            upNextSecondsLeft = null
            playNext()
        }
    }

    fun cancelUpNext() {
        upNextJob?.cancel()
        upNextSecondsLeft = null
    }

    fun playNext() {
        val next = nextItem ?: return cancelUpNext()
        val target = app.serverById(next.serverID) ?: server
        val current = item?.id
        upNextSecondsLeft = null
        isBuffering = true
        scope.launch {
            val full = runCatching { target!!.metadata(next.ratingKey) }.getOrElse { return@launch fail(it.message ?: "The next video couldn't be opened.") }
            // Pressed twice: one step forward, not two.
            if (item?.id == current) begin(full, if (isSleepMix) 0.0 else (full.viewOffset ?: 0) / 1000.0, target!!)
        }
        upNextJob?.cancel()
    }

    // Sleep timer

    private fun fadeFor(remaining: Double) =
        if (sleepTimer.mode != SleepMode.COUNTDOWN || !sleepTimer.fadesOut) 1.0 else (remaining / SleepTimer.fadeDuration).coerceIn(0.0, 1.0)

    private fun sleepTick(remaining: Double) {
        timerFade = fadeFor(remaining)
        applyVolume()
        updateBedtimeLook()
    }

    private fun sleepTimerStarted() {
        bedtimeStart = System.currentTimeMillis()
        if (!Prefs.bool(Prefs.HIDE_SUBTITLES) || selectedSubtitle == null) return
        selectSubtitle(null)
        flash("Subtitles off while you fall asleep")
    }

    private fun sleepTimerFired() {
        pause()
        cancelUpNext()
        endStillWatching()
        pausedBySleepTimer = true
        timerFade = 1.0
        applyVolume()
        report("paused")
        if (Idle.seconds >= 120) SleepStats.note(bedtimeStart, System.currentTimeMillis() - (Idle.seconds * 1000).toLong())
        noteDozedOff()
        if (Prefs.bool(Prefs.BEDTIME_LOOK)) bedtimeLevel = 1f
    }

    // Bedtime: "Still watching?", dozing off, the bedtime look

    /** Input the idle time can't see, or "I'm still here". */
    fun noteActivity() {
        Idle.note()
        noteAwake()
        endStillWatching()
    }

    private fun noteAwake() {
        awakeItem = item ?: return
        awakePosition = currentTime
        startedWhileIdle.clear()
    }

    private fun watchForSleep() {
        val idle = Idle.seconds
        if (idle < 3) noteAwake()
        val deadline = stillWatchingDeadline
        val minutes = StillWatching.minutes
        if (deadline != null) {
            if (idle < 1.5) {
                endStillWatching()
            } else {
                val left = (deadline - clock()) / 1000.0
                stillWatchingLeft = max(0, ceil(left).toInt())
                idleFade = if (sleepTimer.fadesOut) (left / StillWatching.GRACE).coerceIn(0.0, 1.0) else 1.0
                applyVolume()
                if (left <= 0) return sleepTimerFired()
            }
        } else if (minutes > 0 && idle >= minutes * 60) {
            stillWatchingDeadline = clock() + (StillWatching.GRACE * 1000).toLong()
            stillWatchingLeft = StillWatching.GRACE.toInt()
        }
        updateBedtimeLook()
    }

    private fun endStillWatching() {
        if (stillWatchingDeadline == null) return
        stillWatchingDeadline = null
        stillWatchingLeft = null
        idleFade = 1.0
        applyVolume()
        updateBedtimeLook()
    }

    /** After playback stopped with nobody around: remembers where you were last awake, and what played after. */
    private fun noteDozedOff() {
        val awake = awakeItem ?: return
        val current = item
        if (isPrivate || Idle.seconds < 120) return
        val slept = startedWhileIdle.filter { it.id != awake.id }
        val record = DozeRecord(
            date = System.currentTimeMillis(),
            item = JournalItem(awake),
            position = awakePosition,
            itemFinished = awake.id != current?.id,
            sleptThrough = slept.map(::JournalItem),
        )
        SleepJournal.add(record)
        lastDoze = record
        if (slept.any { it.id == current?.id }) quietKey = current?.ratingKey
        if (SleptThroughMode.current != SleptThroughMode.KEEP_UNWATCHED) return
        if (awake.id == current?.id) seek(awakePosition)
        app.scope.launch {
            // The server records the last position first.
            delay(3000)
            SleepJournal.keepUnwatched(record, app::serverById)
        }
    }

    /** "Back to where you dozed off", on the sleep timer's card. */
    fun returnToDoze() {
        val doze = lastDoze ?: return
        lastDoze = null
        if (doze.item.id == item?.id) {
            SleepJournal.remove(doze.id)
            seek(doze.position)
            return play()
        }
        val target = app.serverById(doze.item.serverID) ?: return
        pausedBySleepTimer = false
        noteActivity()
        isBuffering = true
        scope.launch {
            if (SleepJournal.records.firstOrNull { it.id == doze.id }?.needsAnswer == true) SleepJournal.keepUnwatched(doze, app::serverById)
            SleepJournal.remove(doze.id)
            open(target, doze.item.ratingKey) { doze.position }
        }
    }

    /** Dims the picture and warms it as the sleep timer runs out. */
    private fun updateBedtimeLook() {
        if (pausedBySleepTimer) return
        var level = 0.0
        if (Prefs.bool(Prefs.BEDTIME_LOOK)) {
            if (sleepTimer.mode == SleepMode.COUNTDOWN) {
                level = 1 - sleepTimer.remaining / min(600.0, (sleepTimer.chosenMinutes ?: 10) * 60.0)
            } else if (sleepTimer.mode == SleepMode.END_OF_ITEM && sleepTimer.itemsLeft == 0 && duration > 0) {
                level = 1 - (duration - currentTime) / min(600.0, duration)
            }
            stillWatchingLeft?.let { level = max(level, 1 - it / StillWatching.GRACE) }
        }
        val value = level.coerceIn(0.0, 1.0).toFloat()
        if (abs(value - bedtimeLevel) > 0.003 || value == 0f) bedtimeLevel = value
    }

    // Sleep Mix

    private suspend fun startSleepMix() {
        if (shuffled == null && SleepMix.shows.isEmpty()) {
            return fail("Your Sleep Mix is empty. Pick a few comfort shows under Sleep Mix first.")
        }
        val pick = nextMixEpisode(null)
        val target = pick?.let { app.serverFor(it) } ?: return fail("Couldn't reach the servers your Sleep Mix shows are on.")
        open(target, pick.ratingKey) { 0.0 }
    }

    /** A random episode of a random Sleep Mix show, avoiding ones played recently. */
    private suspend fun nextMixEpisode(current: String?): PlexItem? {
        for (show in (shuffled?.let(::listOf) ?: SleepMix.shows).shuffled()) {
            val server = app.serverById(show.serverID) ?: continue
            val episodes = mixEpisodes[show.id]
                ?: runCatching { server.allLeaves(show.ratingKey) }.getOrNull()?.also { mixEpisodes[show.id] = it }
                ?: continue
            val pick = SleepMix.pool(episodes, current, mixRecent, SleepMix.blocked, Prefs.bool(Prefs.MIX_WATCHED_ONLY)).randomOrNull() ?: continue
            mixRecent += pick.id
            if (mixRecent.size > 40) mixRecent.removeFirst()
            return pick
        }
        return null
    }

    /** Keeps this episode out of the Sleep Mix for good, and moves on to another. */
    fun neverPlayInMix() {
        val current = item ?: return
        if (!isSleepMix) return
        SleepMix.block(current)
        flash("The Sleep Mix won't play this episode again.")
        scope.launch {
            if (nextItem == null) nextItem = nextMixEpisode(current.id)
            playNext()
        }
    }

    // Private viewing and messages

    fun togglePrivate() {
        if (isSleepMix) return
        isPrivate = !isPrivate
        if (!isPrivate) report(if (isPlaying) "playing" else "paused")
        flash(if (isPrivate) "Private: this won't change your watch history" else "Private viewing is off")
    }

    fun flash(message: String) {
        toast = message
        toastJob?.cancel()
        toastJob = scope.launch {
            delay(if (message.length > 50) 6000 else 3000)
            toast = null
        }
    }

    // Ending

    private fun finishSession() {
        if (item != null) report("stopped")
        val server = server
        val old = session
        if (isTranscoding && server != null) app.scope.launch { server.stopTranscode(old) }
        cancelUpNext()
    }

    fun close() {
        if (closed) return
        finishSession()
        closed = true
        scope.cancel()
        engine.release()
    }
}
