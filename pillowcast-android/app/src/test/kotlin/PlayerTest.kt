package app.pillowcast.pillowcast

import app.pillowcast.pillowcast.core.*
import app.pillowcast.pillowcast.player.Idle
import app.pillowcast.pillowcast.player.Subtitle
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.robolectric.shadows.ShadowSystemClock
import java.time.Duration

/** The player's behaviour, with a stand-in for the video itself. */
class PlayerTest : PlexTest() {
    @Before
    fun ready() = signIn()

    private fun play(key: String, change: (PlayRequest) -> PlayRequest = { it }) {
        app.play(change(PlayRequest(key)))
        until("$key playing") { player.item?.ratingKey == key && player.isPlaying && !player.isBuffering }
    }

    private fun states(key: String) = fake.timelines.filter { it["ratingKey"] == key }.map { it["state"] }

    @Test
    fun `resumes where you left off, and tells Plex`() {
        play("212")
        assertEquals(12_000L, engine.opened.single().startMs)
        assertTrue("/library/parts/2120/file.mp4" in engine.opened.single().url)
        until("a position report") { "playing" in states("212") }
        pass(5000)
        assertEquals(17.0, player.currentTime, 1.0)
        player.pause()
        until("the pause") { "paused" in states("212") }
        assertFalse(player.isPlaying)
        app.closePlayer()
        until("the end") { "stopped" in states("212") }
        assertTrue(engine.released)
    }

    @Test
    fun `private viewing leaves no trace`() {
        play("212") { it.copy(isPrivate = true) }
        pass(15_000)
        player.pause()
        app.closePlayer()
        pass(2000)
        Thread.sleep(100)
        assertTrue(fake.timelines.isEmpty() && fake.scrobbled.isEmpty())
    }

    @Test
    fun `skips the intro, then the credits into the next episode`() {
        play("211")
        until("the intro skipped") { player.currentTime > 8 }
        until("the next episode known") { player.nextItem != null }
        // Going back over it on purpose doesn't jump out again.
        player.seek(3.0)
        pass(1500)
        assertTrue(player.currentTime < 6)
        assertEquals("Skip Intro", player.skipMarkerLabel)
        player.seek(34.5)
        until("episode 2") { player.item?.ratingKey == "212" }
        until("episode 1 watched") { fake.scrobbled == listOf("211") }
    }

    @Test
    fun `without autoplay, the credits are skipped but nothing more plays`() {
        Prefs.set(Prefs.AUTOPLAY, false)
        play("211") { it.copy(startAt = 33.0) }
        until("the next episode known") { player.nextItem != null }
        pass(3000)
        engine.end()
        pass(15_000)
        assertEquals("211", player.item?.ratingKey)
        assertNull(player.upNextSecondsLeft)
    }

    @Test
    fun `counts down to the next episode`() {
        play("212") { it.copy(startAt = 36.0) }
        until("the next episode known") { player.nextItem != null }
        engine.end()
        until("the countdown") { player.upNextSecondsLeft != null }
        // Back for another look at the ending.
        player.skip(-10)
        assertNull(player.upNextSecondsLeft)
        pass(5000)
        engine.end()
        until("the countdown again") { player.upNextSecondsLeft != null }
        player.cancelUpNext()
        pass(12_000)
        assertEquals("212", player.item?.ratingKey)
        player.playNext()
        player.playNext() // Pressed twice: one step, not two.
        until("episode 3") { player.item?.ratingKey == "213" && player.isPlaying }
        assertTrue(player.currentTime < 5)
    }

    @Test
    fun `after a long pause, play opens a fresh stream at the same place`() {
        play("212")
        player.pause()
        pass(30_000)
        player.play()
        assertEquals("a short pause plays on", 1, engine.opened.size)
        pass(1000)
        val place = player.currentTime
        player.pause()
        pass(10 * 60_000)
        player.play()
        until("a new stream") { engine.opened.size == 2 && player.isPlaying }
        assertEquals(place * 1000, engine.opened[1].startMs.toDouble(), 700.0)
        until("playing on") { player.currentTime > place + 1 }
        assertNull(player.errorMessage)
    }

    @Test
    fun `play pressed the moment the device wakes up isn't undone`() {
        play("212")
        player.pause()
        ShadowSystemClock.advanceBy(Duration.ofHours(8)) // Nothing runs meanwhile.
        player.play()
        until("a new stream") { engine.opened.size == 2 && player.isPlaying }
        pass(2000)
        assertTrue(player.isPlaying)
    }

    @Test
    fun `a stream that stops arriving is opened again`() {
        play("212")
        pass(3000)
        engine.stall()
        until("a new stream") { engine.opened.size == 2 }
        until("playing on") { !player.isBuffering && player.currentTime > 15 }
        // And when the player itself doesn't notice.
        engine.stall(silently = true)
        until("another new stream") { engine.opened.size == 3 }
        until("playing on") { !player.isBuffering && player.currentTime > 16 }
    }

    @Test
    fun `keeps trying while the server sleeps, and plays once it's back`() {
        play("212")
        pass(3000)
        fake.asleep = true
        engine.stall()
        until("a server that's gone") { app.offlineServers.isNotEmpty() }
        pass(60_000)
        assertNull(player.errorMessage)
        fake.asleep = false
        until("playing on", step = 250) { engine.opened.size == 2 && player.currentTime > 15.5 }
        assertFalse("the file was never the problem", player.isTranscoding)
    }

    @Test
    fun `gives up in the end, and Try Again works`() {
        play("212")
        pass(3000)
        fake.asleep = true
        engine.stall()
        until("an error message", step = 250) { player.errorMessage != null }
        assertFalse(player.isBuffering)
        fake.asleep = false
        player.retry()
        until("playing again") { player.isPlaying && !player.isBuffering && player.errorMessage == null && engine.opened.size == 2 }
    }

    @Test
    fun `a stream lost while paused waits for you`() {
        play("212")
        pass(3000)
        player.pause()
        player.failed("io network connection failed", connection = true)
        pass(5000)
        assertEquals(1, engine.opened.size)
        assertNull(player.errorMessage)
        player.play()
        until("a new stream") { engine.opened.size == 2 && player.isPlaying }
    }

    @Test
    fun `a file this device can't play goes through Plex's converter`() {
        play("212")
        player.unsupported()
        until("a converted stream") { engine.opened.size == 2 }
        assertTrue("/video/:/transcode/universal/" in engine.opened[1].url)
        assertTrue(player.isTranscoding)
    }

    @Test
    fun `the sleep timer fades the sound, dims the picture and stops`() {
        play("212") { it.copy(startAt = 0.0, sleep = SleepCommand.Minutes(1)) }
        pass(20_000)
        assertTrue("fading: ${engine.level}", engine.level in 0.05f..0.4f)
        assertTrue(player.bedtimeLevel > 0.2f)
        assertTrue(player.sleepTimer.isFading)
        player.pause()
        val left = player.sleepTimer.remaining
        pass(60_000)
        assertEquals("only counts down while playing", left, player.sleepTimer.remaining, 0.6)
        player.seek(0.0)
        player.play()
        until("the end of the timer") { player.pausedBySleepTimer }
        assertFalse(engine.playing)
        assertEquals("the sound is back for next time", 1f, engine.level)
        player.snooze()
        until("playing on") { player.isPlaying }
        assertEquals(15 * 60.0, player.sleepTimer.remaining, 5.0)
    }

    @Test
    fun `stops when this video ends`() {
        play("212") { it.copy(startAt = 36.0, sleep = SleepCommand.AfterEpisodes(0)) }
        until("the next episode known") { player.nextItem != null }
        engine.end()
        pass(15_000)
        assertEquals("212", player.item?.ratingKey)
        assertTrue(player.pausedBySleepTimer)
        assertNull(player.upNextSecondsLeft)
    }

    @Test
    fun `asks whether you're still watching, and remembers where you dozed off`() {
        Prefs.set(Prefs.STILL_WATCHING, 30)
        play("212") { it.copy(startAt = 36.0) }
        // Asleep from here: the next episodes play by themselves.
        val place = player.currentTime
        until("the next episode known") { player.nextItem != null }
        engine.end()
        until("episode 3 by itself") { player.item?.ratingKey == "213" && player.isPlaying }
        repeat(200) { if (player.stillWatchingLeft == null) { engine.seek(5.0); pass(10_000) } }
        assertNotNull(player.stillWatchingLeft)
        repeat(12) { engine.seek(5.0); pass(10_000) }
        assertTrue(player.pausedBySleepTimer)
        val doze = SleepJournal.records.single()
        assertEquals("212", doze.item.ratingKey)
        assertEquals(place, doze.position, 4.0)
        assertTrue(doze.itemFinished && doze.needsAnswer)
        assertEquals(listOf("213"), doze.sleptThrough.map { it.ratingKey })

        player.returnToDoze()
        until("episode 2 where you dozed off") { player.item?.ratingKey == "212" && player.isPlaying }
        assertEquals(doze.position, engine.opened.last().startMs / 1000.0, 0.5)
        until("both unwatched again") { fake.unscrobbled.containsAll(listOf("212", "213")) }
        assertTrue(SleepJournal.records.isEmpty())
    }

    @Test
    fun `a touch answers Still Watching`() {
        Prefs.set(Prefs.STILL_WATCHING, 30)
        play("212")
        repeat(200) { if (player.stillWatchingLeft == null) { engine.seek(5.0); pass(10_000) } }
        assertNotNull(player.stillWatchingLeft)
        Idle.note()
        pass(1000)
        assertNull(player.stillWatchingLeft)
        assertTrue(player.isPlaying)
        assertEquals(1f, engine.level)
    }

    @Test
    fun `subtitles, sound and quality`() {
        play("212")
        assertEquals(Subtitle.Off, engine.opened[0].subtitle)
        assertEquals(0, engine.opened[0].audio)
        player.selectSubtitle(3)
        until("a stream with subtitles") { engine.opened.size == 2 }
        assertTrue("/library/streams/3" in (engine.opened[1].subtitle as Subtitle.File).url)
        until("the choice saved") { fake.count("PUT /library/parts/2120") == 1 }
        // Subtitles go away when a sleep timer starts, if you want that.
        Prefs.set(Prefs.HIDE_SUBTITLES, true)
        player.sleepTimer.start(30)
        assertNull(player.selectedSubtitle)
        Prefs.set(Prefs.QUALITY, StreamQuality.entries.last().key)
        play("100")
        assertTrue("/video/:/transcode/universal/" in engine.opened[0].url)
    }

    @Test
    fun `the Sleep Mix plays privately, one after another`() {
        app.play(PlayRequest.mix(30))
        until("a message about the empty mix") { player.errorMessage != null }
        SleepMix.toggle(PlexItem(ratingKey = "200", type = "show", title = "Lane", serverID = FakePlex.MACHINE))
        app.play(PlayRequest.mix(30))
        until("an episode") { player.isPlaying && player.nextItem != null }
        assertTrue(player.isPrivate && player.isSleepMix)
        assertEquals(30, player.sleepTimer.chosenMinutes)
        val first = player.item!!
        assertEquals(0L, engine.opened[0].startMs)
        player.neverPlayInMix()
        until("another one") { player.item?.id != first.id && player.isPlaying }
        assertEquals(setOf(first.id), SleepMix.blocked)
        assertTrue(fake.timelines.isEmpty())
    }
}
