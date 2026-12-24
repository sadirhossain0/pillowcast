package app.pillowcast.pillowcast

import app.pillowcast.pillowcast.core.*
import app.pillowcast.pillowcast.ui.HomeData
import app.pillowcast.pillowcast.ui.LibraryData
import app.pillowcast.pillowcast.ui.ListData
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

/** Signing in, browsing and looking after a server. */
class FlowTest : PlexTest() {
    private val server get() = app.connectedServers.single()

    @Test
    fun `signs in with a PIN, finds the server and its video libraries`() {
        signIn()
        assertTrue("code=longstrongcode" in opened.single())
        assertEquals("Test Sleeper", app.user?.displayName)
        assertEquals("the TV player is not a server", FakePlex.NAME, app.servers.single().name)
        assertEquals(listOf("Movies", "TV Shows"), app.libraries.map { it.title })
        // And remembers it.
        app = newApp()
        app.bootstrap()
        until("connecting again") { app.phase == Phase.READY }
        assertEquals("created once and checked once: no second sign-in", 2, fake.count("/api/v2/pins"))
    }

    @Test
    fun `a TV shows a short code for plex tv link`() {
        fake.approveOnCheck = 1000
        app.signIn(tv = true)
        until("the code") { app.linkCode != null }
        assertEquals("ZZZZ", app.linkCode)
        assertTrue(opened.isEmpty())
        app.cancelSignIn()
        assertEquals(Phase.SIGNED_OUT, app.phase)
    }

    @Test
    fun `browsing`() {
        signIn()
        val hubs = waitFor { server.homeHubs() }
        assertTrue(hubs[0].isContinueWatching)
        assertEquals("Crickets", hubs[0].items.single().title)
        val (shows, total) = waitFor { server.libraryItems("2") }
        assertEquals("Sleepy Hollow Lane" to 1, shows.single().title to total)
        assertEquals("Season 1", waitFor { server.children("200") }.single().title)
        assertEquals(3, waitFor { server.children("201") }.size)
        assertEquals(2, waitFor { server.metadata("211") }.markers.size)
        assertEquals("The Quiet Harbor", waitFor { server.search("harbor") }.single().title)
        assertEquals("Wind Down", waitFor { server.playlists() }.single().title)
        assertEquals(2, waitFor { server.playlistItems("300") }.size)
        assertEquals(2, waitFor { server.itemsWithActor("1", 501) }.size)
    }

    private fun playing(what: String, key: String) = until(what) { app.player?.item?.ratingKey == key }

    @Test
    fun `play on a show resumes the episode in progress`() {
        signIn()
        val show = waitFor { server.metadata("200") }
        app.play(show)
        playing("episode 2", "212")
        app.closePlayer()
        until("the last report") { fake.timelines.any { it["state"] == "stopped" } }
        fake.offsets.clear()
        fake.watched += "211"
        app.play(show)
        playing("the first unwatched one", "212")
        app.play(waitFor { server.playlists() }.single())
        playing("the playlist's first video", "100")
        until("what's next in the playlist") { player.nextItem?.ratingKey == "213" }
    }

    @Test
    fun `links find shows and titles`() {
        signIn()
        app.open("pillowcast://play?show=sleepy%20hollow%20lane&sleep=45")
        playing("the show", "212")
        assertEquals(45, player.sleepTimer.chosenMinutes)
        app.open("pillowcast://play?title=Moonlight")
        playing("the movie", "100")
        app.open("pillowcast://play?show=Moonlight")
        until("no such show") { app.notices.any { "Couldn't find" in it } }
        app.closePlayer()
        // A sleep link with nothing playing waits for the next video.
        app.open("pillowcast://sleep?minutes=20")
        app.open("pillowcast://play?title=Moonlight")
        playing("the movie again", "100")
        assertEquals(20, player.sleepTimer.chosenMinutes)
    }

    @Test
    fun `server settings can be read and changed`() {
        signIn()
        assertTrue(server.owned)
        val settings = waitFor { server.settings() }
        assertEquals("not the hidden one", listOf("FriendlyName", "allowMediaDeletion", "ScannerLowPriority", "TranscoderQuality"), settings.map { it.id })
        assertTrue(settings[1].isOn && settings[2].advanced)
        assertEquals("2" to "Prefer higher quality", settings[3].options.last())
        assertFalse(settings[3].accepts("fast"))
        waitFor { server.changeSetting("TranscoderQuality", "2") }
        waitFor { server.changeSetting("FriendlyName", "Attic & Co") }
        assertEquals("2", waitFor { server.settings() }.last().value)
        assertEquals("Attic & Co", fake.prefs["FriendlyName"])
        assertEquals(PlexSession("abc", "Sleepy Hollow Lane · Crickets", "Robin", "Bedroom TV", "paused"), waitFor { server.sessions() }.single())
        waitFor { server.stopSession("abc", "Bedtime") }
        assertEquals(1, fake.count("GET /status/sessions/terminate?sessionId=abc"))
    }

    @Test
    fun `rename, delete and scan`() {
        signIn()
        val harbor = waitFor { server.metadata("101") }
        waitFor { server.edit(harbor, "The Loud Harbor", "Now with gulls.") }
        assertEquals("The Loud Harbor", waitFor { server.metadata("101") }.title)
        // An item from a list that doesn't say which library it's in.
        waitFor { server.edit(PlexItem(ratingKey = "211", type = "episode", title = "x"), "Porch", "") }
        assertEquals(1, fake.count("PUT /library/sections/2/all?type=4&id=211"))
        val playlist = waitFor { server.playlists() }.single()
        waitFor { server.edit(playlist, "Winding Down", "") }
        assertEquals("Winding Down", waitFor { server.playlists() }.single().title)

        assertTrue("/media/101.mp4" in harbor.deleteWarning)
        assertTrue("all 3 episode files" in waitFor { server.metadata("200") }.deleteWarning)
        assertTrue("stay in your library" in playlist.deleteWarning)

        fake.prefs["allowMediaDeletion"] = "false"
        val refused = assertThrows(PlexException::class.java) { waitFor { server.delete(harbor) } }
        assertTrue("Allow media deletion" in refused.message!!)
        fake.prefs["allowMediaDeletion"] = "true"
        waitFor { server.delete(harbor) }
        assertEquals(listOf("100"), waitFor { server.libraryItems("1") }.first.map { it.ratingKey })

        waitFor { server.scan("1") }
        waitFor { server.scan("1", everything = true) }
        waitFor { server.emptyTrash("1") }
        waitFor { server.refreshMetadata("100") }
        assertEquals(
            listOf("GET /library/sections/1/refresh", "GET /library/sections/1/refresh?force=1", "PUT /library/sections/1/emptyTrash", "PUT /library/metadata/100/refresh"),
            fake.requests.takeLast(4),
        )
    }

    @Test
    fun `watched marks reach the server`() {
        signIn()
        val movie = waitFor { server.metadata("101") }
        app.setWatched(movie, true)
        until("watched") { fake.scrobbled == listOf("101") }
        app.setWatched(movie, false)
        until("unwatched") { fake.unscrobbled == listOf("101") }
    }

    @Test
    fun `Plex Home profiles, with and without a PIN`() {
        signIn()
        assertEquals(listOf("Test Sleeper", "Kids"), app.profiles.map { it.title })
        val kids = app.profiles.last()
        assertThrows(PlexException::class.java) { waitFor { app.switchProfile(kids, "0000") } }
        waitFor { app.switchProfile(kids, "1234") }
        until("the profile") { app.phase == Phase.READY && app.user?.title == "Kids" }
        assertEquals("Kids", app.activeProfile?.title)
        // Still that profile after a restart, and back to the account's own.
        app = newApp()
        app.bootstrap()
        until("connecting again") { app.phase == Phase.READY && app.profiles.isNotEmpty() }
        assertEquals("Kids", app.user?.title)
        waitFor { app.switchProfile(app.profiles.first(), null) }
        until("the account") { app.phase == Phase.READY && app.user?.title == "Test Sleeper" }
    }

    @Test
    fun `a server that stops answering shows as offline, and comes back`() {
        signIn()
        fake.asleep = true
        waitFor { app.reconnect(FakePlex.MACHINE) }
        assertEquals(FakePlex.NAME, app.offlineServers.single().name)
        assertNotNull(app.offlineServers.single().error)
        // It refuses the first try, and is found on a later one.
        val tries = fake.requests.size
        app.cameBack()
        until("a refusal", step = 1) { fake.requests.size > tries && app.offlineServers.isNotEmpty() }
        fake.asleep = false
        until("the server coming back") { app.connectedServers.isNotEmpty() }
    }

    @Test
    fun `pages keep what they show when a refresh gets no answer`() {
        signIn()
        val home = HomeData()
        val playlists = ListData()
        val library = LibraryData(app.libraries.first())
        suspend fun refresh() {
            home.load(app)
            playlists.load(app.connectedServers) { it.playlists() }
            library.load(app)
        }
        waitFor { refresh() }
        val before = listOf(home.continueWatching, home.hubs, playlists.items, library.items)
        assertTrue(before.none { it.isNullOrEmpty() })
        fake.asleep = true
        waitFor { refresh() }
        assertEquals(before, listOf(home.continueWatching, home.hubs, playlists.items, library.items))
    }

    @Test
    fun `signing out while still connecting stays signed out`() {
        signIn()
        for (message in listOf("Finding", "Connecting")) {
            secrets.write("plex-user-token", FakePlex.ACCOUNT)
            app = newApp()
            app.bootstrap()
            until(message, step = 0) { app.message.startsWith(message) }
            app.signOut()
            repeat(40) {
                pass(50)
                Thread.sleep(5)
            }
            assertEquals(Phase.SIGNED_OUT, app.phase)
            assertNull(app.user)
            assertTrue(app.servers.isEmpty())
        }
    }

    @Test
    fun `signing out forgets the account`() {
        signIn()
        app.signOut()
        assertEquals(Phase.SIGNED_OUT, app.phase)
        assertTrue(secrets.values.isEmpty())
        assertNull(app.user)
    }
}
