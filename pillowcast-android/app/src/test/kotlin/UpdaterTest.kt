package app.pillowcast.pillowcast

import app.pillowcast.pillowcast.core.UpdatePhase
import app.pillowcast.pillowcast.core.Updater
import kotlinx.coroutines.runBlocking
import mockwebserver3.Dispatcher
import mockwebserver3.MockResponse
import mockwebserver3.MockWebServer
import mockwebserver3.RecordedRequest
import okio.ByteString.Companion.encodeUtf8
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class UpdaterTest : AppTest() {
    private var tag = "v2.0.0"
    private var asset = Updater.ASSET
    private var digest: String? = null
    private var downloads = 0
    private val github = MockWebServer().apply {
        dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                if (request.url.encodedPath == "/download") {
                    downloads++
                    return MockResponse(body = "the new version")
                }
                val sum = digest?.let { """, "digest": "$it"""" }.orEmpty()
                return MockResponse(body = """{"tag_name": "$tag", "assets": [{"name": "$asset", "browser_download_url": "${url("/download")}"$sum}]}""")
            }
        }
        start()
    }
    private val folder get() = File(context.cacheDir, "updates")

    @After
    fun stop() = github.close()

    private fun checked() = Updater(context, "1.0.0", github.url("/latest").toString()).also { runBlocking { it.check() } }

    @Test
    fun `compares dotted numbers, not text`() {
        assertEquals(1, Updater.compareVersions("1.10.0", "1.9.0"))
        assertEquals(1, Updater.compareVersions("v1.0.1", "1.0.0"))
        assertEquals(0, Updater.compareVersions("1.0", "1.0.0"))
        assertEquals(0, Updater.compareVersions("1.0.0+7", "1.0.0"))
        assertEquals(-1, Updater.compareVersions("0.9", "1.0"))
    }

    @Test
    fun `reads the Android download and notes from the release`() {
        val release = Updater.parseRelease(
            JSONObject(
                """{"tag_name": "v1.2.3", "body": "  ## Fixes\n- Subtitles   ", "assets": [{"name": "Pillowcast-mac.zip", "browser_download_url": "https://example.com/mac"},
                {"name": "Pillowcast-android.apk", "browser_download_url": "https://example.com/apk", "digest": "sha256:ABC"}]}""",
            ),
        )!!
        assertEquals(listOf("1.2.3", "https://example.com/apk", "abc"), listOf(release.version, release.download, release.sha256))
        assertEquals(
            listOf("Fixes" to true, "•  Subtitles" to false, "See the docs and code." to false),
            Updater.noteLines(release.notes + "\n\nSee **[the docs](https://x)** and `code`."),
        )
        assertNull(Updater.parseRelease(JSONObject("""{"tag_name": "v1", "assets": []}""")))
    }

    @Test
    fun `up to date, nothing is downloaded`() {
        tag = "v1.0.0"
        assertEquals(UpdatePhase.UP_TO_DATE, checked().phase)
        assertEquals(0, downloads)
    }

    @Test
    fun `a newer version is downloaded, checked and made ready`() {
        digest = "sha256:" + "the new version".encodeUtf8().sha256().hex()
        val u = checked()
        assertEquals(u.message, UpdatePhase.READY, u.phase)
        assertEquals("2.0.0", u.ready?.version)
        assertEquals("the new version", File(folder, Updater.ASSET).readText())
    }

    @Test
    fun `a download that doesn't match GitHub's checksum is thrown away`() {
        digest = "sha256:" + "0".repeat(64)
        val u = checked()
        assertEquals(UpdatePhase.FAILED, u.phase)
        assertTrue("checksum" in u.message!!)
        assertNull(u.ready)
        assertFalse(folder.exists())
    }

    @Test
    fun `a release without a download for this device is reported`() {
        asset = "Pillowcast-mac.zip"
        val u = checked()
        assertEquals(UpdatePhase.FAILED, u.phase)
        assertTrue("no download" in u.message!!)
    }
}
