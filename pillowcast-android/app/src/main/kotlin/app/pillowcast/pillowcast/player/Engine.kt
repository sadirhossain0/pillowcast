package app.pillowcast.pillowcast.player

import android.content.Context
import android.net.Uri
import androidx.annotation.OptIn
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.Tracks
import androidx.media3.common.VideoSize
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector
import androidx.media3.exoplayer.mediacodec.MediaCodecUtil
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import app.pillowcast.pillowcast.core.Http
import java.util.concurrent.TimeUnit

/** A stream to play, and which of its tracks. */
data class Stream(
    val url: String,
    val headers: Map<String, String> = emptyMap(),
    val startMs: Long = 0,
    /** The nth audio track in the file; null for whichever comes first. */
    val audio: Int? = null,
    val subtitle: Subtitle = Subtitle.Off,
)

sealed interface Subtitle {
    data object Off : Subtitle

    /** The nth subtitle track in the file. */
    data class Inside(val index: Int) : Subtitle

    /** A subtitle file next to the video. */
    data class File(val url: String, val codec: String?, val language: String?) : Subtitle
}

/** What the player needs from whatever plays the video. */
interface Engine {
    interface Listener {
        fun playingChanged(playing: Boolean)
        fun bufferingChanged(buffering: Boolean)
        fun durationKnown(seconds: Double)
        fun ended()

        /** [connection]: the network rather than the file. */
        fun failed(message: String, connection: Boolean)

        /** This device has no decoder for the chosen sound or picture. */
        fun unsupported()

        /** Android paused it: headphones unplugged, or another app took over the sound. */
        fun interrupted()
        fun videoSizeChanged(width: Int, height: Int)
    }

    var listener: Listener?

    /** Seconds. */
    val position: Double
    fun open(stream: Stream)
    fun choose(audio: Int?, subtitle: Subtitle)
    fun play()
    fun pause()
    fun seek(seconds: Double)
    fun setSpeed(speed: Float)
    fun setVolume(volume: Float)

    /** Off while nobody sees the picture: only the sound is decoded, which saves battery. */
    fun setVideoEnabled(on: Boolean)
    fun release()
}

/** Media3's ExoPlayer: Android's own decoders. */
@OptIn(UnstableApi::class)
class ExoEngine(context: Context, hardwareVideo: Boolean) : Engine, Player.Listener {
    private val requests = OkHttpDataSource.Factory(Http.client.newBuilder().readTimeout(30, TimeUnit.SECONDS).build())

    val player: ExoPlayer = ExoPlayer.Builder(
        context,
        DefaultRenderersFactory(context).setEnableDecoderFallback(true).apply { if (!hardwareVideo) setMediaCodecSelector(softwareFirst) },
        DefaultMediaSourceFactory(requests),
    )
        .setAudioAttributes(AudioAttributes.Builder().setUsage(C.USAGE_MEDIA).setContentType(C.AUDIO_CONTENT_TYPE_MOVIE).build(), true)
        .setHandleAudioBecomingNoisy(true)
        .build()

    override var listener: Engine.Listener? = null
    private var stream = Stream("")
    private var toldPlaying = false
    private var toldBuffering = true

    init {
        player.addListener(this)
    }

    override val position get() = player.currentPosition / 1000.0

    override fun open(stream: Stream) {
        this.stream = stream
        requests.setDefaultRequestProperties(stream.headers)
        val item = MediaItem.Builder().setUri(stream.url)
        val file = stream.subtitle as? Subtitle.File
        if (file != null) {
            item.setSubtitleConfigurations(
                listOf(
                    MediaItem.SubtitleConfiguration.Builder(Uri.parse(file.url))
                        .setId(FILE_ID)
                        .setLanguage(file.language)
                        .setMimeType(
                            when (file.codec) {
                                "ass", "ssa" -> MimeTypes.TEXT_SSA
                                "vtt", "webvtt" -> MimeTypes.TEXT_VTT
                                "ttml" -> MimeTypes.APPLICATION_TTML
                                else -> MimeTypes.APPLICATION_SUBRIP
                            },
                        )
                        .build(),
                ),
            )
        }
        player.trackSelectionParameters = player.trackSelectionParameters.buildUpon()
            .clearOverrides()
            .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, stream.subtitle == Subtitle.Off)
            .build()
        player.setMediaItem(item.build(), stream.startMs)
        player.prepare()
        player.playWhenReady = true
    }

    override fun choose(audio: Int?, subtitle: Subtitle) {
        stream = stream.copy(audio = audio, subtitle = subtitle)
        applyChoice(player.currentTracks)
    }

    private fun applyChoice(tracks: Tracks) {
        if (tracks.isEmpty) return
        val audio = tracks.groups.filter { it.type == C.TRACK_TYPE_AUDIO }
        val text = tracks.groups.filter { it.type == C.TRACK_TYPE_TEXT }
        val wantedAudio = stream.audio?.let(audio::getOrNull)
        val wantedText = when (val s = stream.subtitle) {
            Subtitle.Off -> null
            is Subtitle.Inside -> text.filterNot(::isFile).getOrNull(s.index)
            is Subtitle.File -> text.firstOrNull(::isFile)
        }
        val video = tracks.groups.filter { it.type == C.TRACK_TYPE_VIDEO }
        val noSound = audio.isNotEmpty() && (wantedAudio?.let { !it.isSupported } ?: audio.none { it.isSupported })
        if (noSound || video.isNotEmpty() && video.none { it.isSupported }) {
            listener?.unsupported()
            return
        }
        val old = player.trackSelectionParameters
        val new = old.buildUpon().clearOverrides().setTrackTypeDisabled(C.TRACK_TYPE_TEXT, wantedText == null).apply {
            for (group in listOfNotNull(wantedAudio, wantedText)) addOverride(TrackSelectionOverride(group.mediaTrackGroup, 0))
        }.build()
        if (new != old) player.trackSelectionParameters = new
    }

    /** Tracks from a file beside the video keep its id, with a number in front. */
    private fun isFile(group: Tracks.Group) = group.getTrackFormat(0).id?.endsWith(FILE_ID) == true

    override fun play() = player.play()
    override fun pause() = player.pause()
    override fun seek(seconds: Double) = player.seekTo((seconds * 1000).toLong())
    override fun setSpeed(speed: Float) {
        player.playbackParameters = PlaybackParameters(speed)
    }

    override fun setVolume(volume: Float) {
        player.volume = volume
    }

    override fun setVideoEnabled(on: Boolean) {
        player.trackSelectionParameters = player.trackSelectionParameters.buildUpon().setTrackTypeDisabled(C.TRACK_TYPE_VIDEO, !on).build()
    }

    override fun release() {
        listener = null
        player.release()
    }

    // Player.Listener

    override fun onEvents(player: Player, events: Player.Events) {
        val state = player.playbackState
        val active = state == Player.STATE_BUFFERING || state == Player.STATE_READY
        val playing = active && player.playWhenReady && player.playbackSuppressionReason == Player.PLAYBACK_SUPPRESSION_REASON_NONE
        val buffering = state == Player.STATE_BUFFERING
        if (buffering != toldBuffering && state != Player.STATE_IDLE) {
            toldBuffering = buffering
            listener?.bufferingChanged(buffering)
        }
        if (player.duration != C.TIME_UNSET) listener?.durationKnown(player.duration / 1000.0)
        if (playing != toldPlaying) {
            toldPlaying = playing
            listener?.playingChanged(playing)
        }
    }

    override fun onPlaybackStateChanged(playbackState: Int) {
        if (playbackState == Player.STATE_ENDED) listener?.ended()
    }

    override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
        if (!playWhenReady && reason != Player.PLAY_WHEN_READY_CHANGE_REASON_USER_REQUEST &&
            reason != Player.PLAY_WHEN_READY_CHANGE_REASON_END_OF_MEDIA_ITEM
        ) {
            listener?.interrupted()
        }
    }

    override fun onTracksChanged(tracks: Tracks) = applyChoice(tracks)

    override fun onVideoSizeChanged(videoSize: VideoSize) {
        if (videoSize.width > 0) listener?.videoSizeChanged((videoSize.width * videoSize.pixelWidthHeightRatio).toInt(), videoSize.height)
    }

    override fun onPlayerError(error: PlaybackException) {
        val connection = error.errorCode in listOf(
            PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_FAILED,
            PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_TIMEOUT,
            PlaybackException.ERROR_CODE_TIMEOUT,
        )
        listener?.failed(error.errorCodeName.removePrefix("ERROR_CODE_").lowercase().replace('_', ' '), connection)
    }

    private companion object {
        const val FILE_ID = "pillowcast-subtitles"

        /** For devices whose video chip shows a black picture. */
        val softwareFirst = MediaCodecSelector { type, secure, tunneling ->
            val all = MediaCodecUtil.getDecoderInfos(type, secure, tunneling)
            if (MimeTypes.isVideo(type)) all.sortedByDescending { it.softwareOnly } else all
        }
    }
}
