package app.pillowcast.pillowcast

import app.pillowcast.pillowcast.core.*
import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.time.LocalDateTime
import java.time.ZoneId

class CoreTest : AppTest() {
    private val String.json get() = JSONObject(this)

    // Plex's answers

    @Test
    fun `an episode with markers, streams and progress`() {
        val item = PlexItem.from(
            """{"ratingKey": 211, "type": "episode", "title": "The Porch Light", "grandparentTitle": "Sleepy Hollow Lane", "index": "3",
              "parentIndex": 1, "duration": 40000, "viewOffset": 10000,
              "Marker": [{"type": "credits", "startTimeOffset": 34000, "endTimeOffset": 40000}, {"type": "intro", "startTimeOffset": 2000, "endTimeOffset": 8000},
                {"type": "commercial", "startTimeOffset": 1, "endTimeOffset": 2}, {"type": "intro", "startTimeOffset": 9000, "endTimeOffset": 9000}],
              "Media": {"Part": [{"id": 7, "key": "/library/parts/7/file.mkv", "indexes": "sd", "Stream": [{"id": 1, "streamType": 1},
                {"id": 2, "streamType": 2, "displayTitle": "English"}, {"id": 3, "streamType": 3, "key": "/library/streams/3", "language": "French"}]}]}}""".json,
        )
        assertEquals("211", item.ratingKey)
        assertEquals(3, item.index)
        assertTrue(item.isPlayable)
        assertEquals("S1 · E3", item.episodeCode)
        assertEquals(0.25f, item.progress!!, 0.001f)
        assertEquals(listOf("intro", "credits"), item.markers.map { it.type })
        assertEquals(2.0, item.markers[0].start, 0.0)
        assertTrue(item.part!!.hasPreviewThumbnails)
        assertEquals("English", item.part!!.audioStreams.single().label)
        assertTrue(item.part!!.subtitleStreams.single().isExternal)
    }

    @Test
    fun `connections are ranked local first, relay last`() {
        val r = PlexResource(
            """{"name": "S", "provides": "server,player", "clientIdentifier": "x", "connections": [{"uri": "a", "relay": true},
              {"uri": "b", "local": true, "protocol": "http"}, {"uri": "c", "local": "1", "protocol": "https"}, {"uri": "d"}]}""".json,
        )
        assertTrue(r.isServer)
        assertEquals(listOf("c", "b", "d", "a"), r.connections.sortedBy { it.rank }.map { it.uri })
    }

    @Test
    fun `times and queries`() {
        assertEquals("1:05", formatTime(65.0))
        assertEquals("1:02:05", formatTime(3725.0))
        assertEquals("1 min", minutesText(1))
        assertEquals("1 hr 30 min", minutesText(90))
        assertEquals("a+b=c%26d&x=y", encodeQuery(listOf("a b" to "c&d", "x" to "y")))
    }

    @Test
    fun `home users from the old XML endpoint`() {
        val user = xmlElements("""<MediaContainer><User id="5" uuid="abc" title="Kid &amp; Co" protected="1"/></MediaContainer>""", "User")
            .map { PlexHomeUser(JSONObject(it)) }.single()
        assertEquals(5L, user.id)
        assertEquals("Kid & Co", user.title)
        assertTrue(user.isProtected)
    }

    // Playback rules

    @Test
    fun `a stream counts as stalled only after 20 seconds in a row`() {
        val watch = StallWatch()
        fun at(seconds: Int, stalled: Boolean = true) = watch.update(stalled, seconds * 1000L)
        assertFalse(at(0))
        assertFalse(at(19))
        assertFalse(at(19, stalled = false))
        assertFalse(at(20))
        assertFalse(at(39))
        assertTrue(at(40))
        assertFalse(at(41)) // Then it starts counting again.
        watch.reset()
        assertFalse(at(62))
        assertTrue(at(82))
    }

    @Test
    fun `recovery waits longer each time and gives up after three minutes`() {
        val r = Recovery()
        assertEquals(listOf(0L, 2000, 4000, 8000, 15000, 15000), List(6) { r.next(1000) })
        assertNull(r.next(1000 + Recovery.LIMIT + 1))
        assertFalse(r.isActive)
        assertEquals(0L, r.next(500_000))
        r.recovered(501_000)
        assertFalse(r.isActive)
        assertEquals("lost again straight away: keeps counting", 2000L, r.next(502_000))
        assertEquals("only tries the server answered count", listOf(false, false, false, true), List(4) { r.openedInVain() })
        r.stop()
        assertFalse(r.openedInVain())
    }

    @Test
    fun `a video that stops early was cut off, unless it stops there every time`() {
        assertTrue(endedEarly(600.0, 2400.0))
        assertFalse(endedEarly(2390.0, 2400.0))
        assertFalse(endedEarly(38.0, 40.0))
        assertFalse(endedEarly(600.0, 0.0))
        assertFalse(endedEarly(602.0, 2400.0, lastEarlyEnd = 600.0))
        assertTrue(endedEarly(900.0, 2400.0, lastEarlyEnd = 600.0))
    }

    private fun marker(type: String) = PlexMarker(1, type, 1.0, 9.0, type == "credits")

    @Test
    fun `intros and credits skip by themselves`() {
        assertTrue(Prefs.bool(Prefs.AUTO_SKIP_INTRO) && Prefs.bool(Prefs.AUTO_SKIP_CREDITS))
        assertEquals(AutoSkip.SKIP, autoSkipAction(marker("intro"), true, false, skipGoesToNext = false, nextWouldPlay = false))
        assertEquals(AutoSkip.NONE, autoSkipAction(marker("intro"), false, true, skipGoesToNext = false, nextWouldPlay = true))
        // Credits go on to the next episode only when it would play anyway.
        val credits = marker("credits")
        assertEquals(AutoSkip.SKIP, autoSkipAction(credits, true, true, skipGoesToNext = true, nextWouldPlay = true))
        assertEquals(AutoSkip.TO_MARKER_END, autoSkipAction(credits, true, true, skipGoesToNext = true, nextWouldPlay = false))
        assertEquals(AutoSkip.SKIP, autoSkipAction(credits, true, true, skipGoesToNext = false, nextWouldPlay = false))
        assertEquals(AutoSkip.NONE, autoSkipAction(credits, true, false, skipGoesToNext = true, nextWouldPlay = true))
    }

    @Test
    fun `preview pictures are found by time`() {
        val frames = listOf(byteArrayOf(1, 1), byteArrayOf(2, 2, 2), byteArrayOf(3))
        val header = ByteBuffer.allocate(64 + 4 * 8).order(ByteOrder.LITTLE_ENDIAN)
        byteArrayOf(0x89.toByte(), 0x42, 0x49, 0x46, 0x0D, 0x0A, 0x1A, 0x0A).forEachIndexed { i, b -> header.put(i, b) }
        header.putInt(12, 3).putInt(16, 2000)
        var offset = header.capacity()
        for (i in 0..3) {
            header.putInt(64 + i * 8, if (i == 3) -1 else i).putInt(68 + i * 8, offset)
            if (i < 3) offset += frames[i].size
        }
        val previews = PreviewThumbnails.parse(header.array() + frames.reduce { a, b -> a + b })!!
        assertEquals(3, previews.count)
        assertArrayEquals(frames[0], previews.jpeg(previews.indexAt(0.0)))
        assertArrayEquals(frames[1], previews.jpeg(previews.indexAt(3.9)))
        assertArrayEquals(frames[2], previews.jpeg(previews.indexAt(100.0)))
        assertNull(PreviewThumbnails.parse(ByteArray(100)))
        assertNull(PreviewThumbnails.parse(ByteArray(3)))
    }

    // Links

    @Test
    fun `links to play something`() {
        assertEquals(ShortcutLink.Play("Friends", true, false, SleepCommand.Minutes(45)), ShortcutLink.parse("pillowcast://play?show=Friends&sleep=45"))
        assertEquals(ShortcutLink.Play("Heat", false, true, null), ShortcutLink.parse("pillowcast://watch?title=Heat&private"))
        assertEquals(ShortcutLink.Play("The Office", true, false, null), ShortcutLink.parse("pillowcast://play?show=The%20Office"))
        assertNull(ShortcutLink.parse("pillowcast://play"))
        assertNull(ShortcutLink.parse("https://example.com/play?show=x"))
    }

    @Test
    fun `links for the sleep timer and the player`() {
        fun sleep(s: String) = (ShortcutLink.parse("pillowcast://$s") as? ShortcutLink.Sleep)?.command
        assertEquals(SleepCommand.Minutes(30), sleep("sleep?minutes=30"))
        assertEquals(SleepCommand.Minutes(1440), sleep("sleep?minutes=99999"))
        assertEquals(SleepCommand.Off, sleep("sleep?minutes=0"))
        assertEquals(SleepCommand.AfterEpisodes(2), sleep("sleep?episodes=2"))
        assertEquals(SleepCommand.AfterEpisodes(0), sleep("timer?end"))
        assertEquals(SleepCommand.Off, sleep("sleep?off"))
        assertNull(sleep("sleep"))
        assertEquals(ShortcutLink.Pause, ShortcutLink.parse("pillowcast://pause"))
        assertEquals(ShortcutLink.Pause, ShortcutLink.parse("pillowcast:pause"))
        assertEquals(ShortcutLink.Resume, ShortcutLink.parse("pillowcast://resume"))
        assertEquals(ShortcutLink.Toggle, ShortcutLink.parse("pillowcast://play-pause"))
        assertEquals(ShortcutLink.Mix(60), ShortcutLink.parse("pillowcast://mix?sleep=60"))
        assertEquals(ShortcutLink.Mix(null), ShortcutLink.parse("PILLOWCAST://SleepMix"))
    }

    // Sleep timer

    @Test
    fun `the timer counts down, then fires`() {
        val t = SleepTimer()
        var fired = 0
        var starts = 0
        t.onFire = { fired++ }
        t.onStart = { starts++ }
        t.start(1)
        assertEquals("1:00", t.shortLabel)
        t.advance(30.0)
        t.extend(1)
        assertEquals(90.0, t.remaining, 0.0)
        assertEquals("adding to a countdown isn't a new start", 1, starts)
        t.advance(90.0)
        assertEquals(1, fired)
        assertFalse(t.isActive)
    }

    @Test
    fun `after N more episodes`() {
        val t = SleepTimer()
        SleepCommand.AfterEpisodes(2).apply(t)
        assertEquals("+2", t.shortLabel)
        assertFalse(t.itemEnded())
        assertFalse(t.itemEnded())
        assertEquals("Sleeping after this video", t.endOfItemLabel)
        assertTrue(t.itemEnded())
        assertFalse(t.isActive)
        assertFalse(t.itemEnded())
        t.extend(SleepTimer.SNOOZE)
        assertEquals(SleepMode.COUNTDOWN, t.mode)
        SleepCommand.Off.apply(t)
        assertEquals(SleepMode.OFF, t.mode)
        assertEquals(180.0, SleepTimer.fadeDuration, 0.0)
        Prefs.set(Prefs.SLEEP_FADE_MINUTES, 10)
        assertEquals(600.0, SleepTimer.fadeDuration, 0.0)
    }

    // Bedtime

    private fun ep(n: Int, show: String = "Lane") = JournalItem("s", "$n", show, season = 1, episode = n)
    private fun millis(day: Int, hour: Int) = LocalDateTime.of(2026, 3, day, hour, 0).atZone(ZoneId.systemDefault()).toInstant().toEpochMilli()

    @Test
    fun `what you slept through, and when, in words`() {
        fun slept(vararg items: JournalItem) = DozeRecord(0, ep(1), 10.0, sleptThrough = items.toList()).sleptSummary
        assertEquals("episode 4", slept(ep(4)))
        assertEquals("episodes 4–6", slept(ep(4), ep(5), ep(6)))
        assertEquals("episodes 4, 6", slept(ep(4), ep(6)))
        assertEquals("the next 2 videos", slept(ep(4), ep(5, "Other")))

        fun at(day: Int, hour: Int) = DozeRecord(millis(day, hour), ep(1), 0.0).whenText(millis(12, 9)) // A Thursday morning.
        assertEquals("last night", at(12, 1))
        assertEquals("last night", at(11, 23))
        assertEquals("yesterday", at(11, 14))
        assertEquals("on Tuesday", at(10, 23))
    }

    @Test
    fun `the journal and Sleep Mix survive a restart`() {
        val record = DozeRecord(System.currentTimeMillis(), ep(2), 42.0, sleptThrough = listOf(ep(3)))
        SleepJournal.add(record)
        val show = PlexItem(ratingKey = "200", type = "show", title = "Lane", serverID = "s")
        SleepMix.toggle(show)
        SleepMix.block(PlexItem(ratingKey = "7", type = "episode", title = "E", serverID = "s"))
        reload()
        assertEquals(record, SleepJournal.records.single())
        assertTrue(SleepJournal.bannerRecord!!.needsAnswer)
        assertEquals("Lane", SleepMix.shows.single().title)
        assertEquals(setOf("s/7"), SleepMix.blocked)
        SleepMix.toggle(show)
        SleepMix.clearBlocked()
        reload()
        assertTrue(SleepMix.shows.isEmpty() && SleepMix.blocked.isEmpty())
    }

    @Test
    fun `the mix keeps to watched episodes, and never blocked or repeated ones`() {
        fun e(key: String, watched: Boolean) = PlexItem(ratingKey = key, type = "episode", title = key, viewCount = if (watched) 1 else null)
        val eps = listOf(e("1", true), e("2", false), e("3", true), e("4", true))
        fun keys(l: List<PlexItem>) = l.map { it.ratingKey }
        assertEquals(listOf("1", "3", "4"), keys(SleepMix.pool(eps, watchedOnly = true)))
        assertEquals(listOf("2"), keys(SleepMix.pool(listOf(eps[1]), watchedOnly = true)))
        assertEquals(listOf("4"), keys(SleepMix.pool(eps, current = eps[0].id, blocked = setOf(eps[2].id), watchedOnly = true)))
        assertEquals(listOf("1", "4"), keys(SleepMix.pool(eps, recent = listOf(eps[1].id, eps[2].id))))
        assertEquals(4, SleepMix.pool(eps, recent = eps.map { it.id }).size)
    }

    @Test
    fun `sleep stats`() {
        assertNull(SleepStats.typical(listOf(20.0, 25.0, 30.0, 22.0)))
        val nights = listOf(24.0, 18.0, 31.0, 22.0, 27.0, 40.0, 20.0)
        assertEquals(24, SleepStats.typical(nights))
        // Four nights in five fall asleep by 31 minutes: 31 + 10 → 45.
        assertEquals(45, SleepStats.suggest(nights))
        assertEquals(120, SleepStats.suggest(listOf(100.0, 110.0, 115.0, 120.0, 130.0)))
        assertEquals(15, SleepStats.suggest(listOf(3.0, 4.0, 5.0, 2.0, 4.0)))

        val minute = 60_000L
        val day = 24 * 60 * minute
        val night = millis(1, 23)
        SleepStats.note(night, night + 20 * minute)
        SleepStats.note(night + 50 * minute, night + 80 * minute) // Later the same night: replaces it.
        SleepStats.note(night + day, night + day + 25 * minute)
        SleepStats.note(night + day, night + day + 20_000) // Too short to count.
        reload()
        assertEquals(listOf(25.0, 30.0), SleepStats.nights.map { it.minutes })
        for (i in 2L..4) SleepStats.note(night + i * day, night + i * day + (20 + i) * minute)
        assertEquals("You usually drift off about 24 minutes in.", SleepStats.sentence)
    }

    @Test
    fun `Go to Sleep plays the mix, or what you were watching`() {
        val episode = PlexItem(ratingKey = "77", type = "episode", title = "Pilot", serverID = "srv", grandparentTitle = "Night Shift", parentIndex = 2, index = 4)
        val mix = GoToSleep.plan(listOf(episode), 3, 45, true)!!
        assertTrue(mix.request.sleepMix && mix.request.isPrivate && mix.request.startDimmed)
        assertEquals(SleepCommand.Minutes(45), mix.request.sleep)
        assertEquals("Your Sleep Mix (3 shows) · 45-minute sleep timer · screen dimmed", mix.summary)
        val last = GoToSleep.plan(listOf(episode), 0, 0, false)!!
        assertEquals("77" to "srv", last.request.ratingKey to last.request.serverID)
        assertNull(last.request.sleep)
        assertEquals("Night Shift S2 E4 · no sleep timer", last.summary)
        assertNull(GoToSleep.plan(emptyList(), 0, 60, false))
        assertEquals(60, Prefs.int(Prefs.GO_TO_SLEEP_MINUTES))
    }

    // Coming from the Flutter app

    @Test
    fun `settings, Sleep Mix and journal come along from the app before this one`() {
        context.getSharedPreferences("pillowcast", 0).edit().clear().commit()
        context.getSharedPreferences("FlutterSharedPreferences", 0).edit()
            .putBoolean("flutter.autoplayNext", false)
            .putLong("flutter.goToSleepMinutes", 90)
            .putString("flutter.look", "ember")
            .putString("flutter.volume", "VGhpcyBpcyB0aGUgcHJlZml4IGZvciBEb3VibGUu80.0")
            .putString("flutter.sleepMixShows", """[{"serverID":"s","ratingKey":"200","title":"Lane"}]""")
            .putString(
                "flutter.sleepJournal",
                """[{"id":"a1","date":"${LocalDateTime.now().minusHours(5)}","item":{"serverID":"s","ratingKey":"5","title":"Lane","season":1,"episode":2},"position":61.5}]""",
            ).commit()
        reload()
        assertFalse(Prefs.bool(Prefs.AUTOPLAY))
        assertEquals(90, Prefs.int(Prefs.GO_TO_SLEEP_MINUTES))
        assertEquals("ember", Prefs.string(Prefs.LOOK))
        assertNull(Prefs.stringOrNull("volume"))
        assertEquals("Lane", SleepMix.shows.single().title)
        assertEquals(61.5, SleepJournal.records.single().position, 0.0)
        assertTrue(System.currentTimeMillis() - SleepJournal.records.single().date in 4 * 3600_000L..6 * 3600_000L)
        // Only once: later changes stay.
        Prefs.set(Prefs.AUTOPLAY, true)
        reload()
        assertTrue(Prefs.bool(Prefs.AUTOPLAY))
    }
}
