package app.pillowcast.pillowcast.core

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.os.Build
import android.provider.Settings
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.FileProvider
import androidx.core.net.toUri
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runInterruptible
import okhttp3.Request
import org.json.JSONObject
import java.io.File
import java.security.DigestInputStream
import java.security.MessageDigest

enum class UpdatePhase { IDLE, CHECKING, DOWNLOADING, READY, UP_TO_DATE, FAILED }

/** A release on GitHub with this platform's download, and the SHA-256 GitHub lists for it. */
data class UpdateRelease(val version: String, val download: String, val sha256: String?, val notes: String?)

/**
 * Keeps Pillowcast up to date from the project's GitHub releases: downloads a newer version, checks it against
 * GitHub's checksum, then opens Android's installer, which asks before installing.
 */
class Updater(
    private val context: Context,
    private val currentVersion: String,
    private val latestRelease: String = "https://api.github.com/repos/sadirhossain0/pillowcast/releases/latest",
) {
    var phase by mutableStateOf(UpdatePhase.IDLE)
        private set
    var message by mutableStateOf<String?>(null)
        private set
    var ready by mutableStateOf<UpdateRelease?>(null)
        private set
    private var file: File? = null

    val busy get() = phase == UpdatePhase.CHECKING || phase == UpdatePhase.DOWNLOADING

    val status
        get() = when (phase) {
            UpdatePhase.IDLE -> "Not checked yet"
            UpdatePhase.CHECKING -> "Checking…"
            UpdatePhase.DOWNLOADING -> "Downloading…"
            UpdatePhase.READY -> message ?: "Version ${ready?.version} is ready"
            UpdatePhase.UP_TO_DATE -> "Up to date"
            UpdatePhase.FAILED -> message ?: "Couldn't check for updates"
        }

    /** Checks a little after launch and then every few hours, when automatic updates are on. */
    fun start(scope: CoroutineScope) = scope.launch {
        delay(20_000)
        while (true) {
            if (Prefs.bool(Prefs.AUTO_UPDATE) && phase != UpdatePhase.READY) check()
            delay(6 * 3600_000L)
        }
    }

    private fun set(phase: UpdatePhase, message: String? = null) {
        this.phase = phase
        this.message = message
    }

    suspend fun check() {
        if (busy) return
        set(UpdatePhase.CHECKING)
        try {
            val json = JSONObject(String(fetch(latestRelease)))
            val release = parseRelease(json) ?: throw PlexException("The newest release has no download for this device.")
            if (compareVersions(release.version, currentVersion) <= 0) return set(UpdatePhase.UP_TO_DATE)
            set(UpdatePhase.DOWNLOADING)
            file = download(release)
            ready = release
            set(UpdatePhase.READY)
        } catch (e: CancellationException) {
            throw e
        } catch (e: PlexException) {
            set(UpdatePhase.FAILED, e.message)
        } catch (_: Exception) {
            set(UpdatePhase.FAILED, "Couldn't check for updates. Try again later.")
        }
    }

    private fun request(url: String) = Request.Builder().url(url).header("User-Agent", "Pillowcast/$currentVersion").build()

    private suspend fun fetch(url: String) = runInterruptible(Dispatchers.IO) {
        Http.client.newCall(request(url)).execute().use {
            if (!it.isSuccessful) throw PlexException("GitHub didn't answer the update check. Try again later.")
            it.body.bytes()
        }
    }

    private suspend fun download(release: UpdateRelease): File = runInterruptible(Dispatchers.IO) {
        val folder = File(context.cacheDir, "updates").apply {
            deleteRecursively()
            mkdirs()
        }
        val file = File(folder, ASSET)
        val digest = MessageDigest.getInstance("SHA-256")
        Http.client.newCall(request(release.download)).execute().use { response ->
            if (!response.isSuccessful) throw PlexException("The update couldn't be downloaded.")
            DigestInputStream(response.body.byteStream(), digest).use { input -> file.outputStream().use { input.copyTo(it) } }
        }
        val actual = digest.digest().joinToString("") { "%02x".format(it) }
        if (release.sha256 != null && actual != release.sha256) {
            folder.deleteRecursively()
            throw PlexException("The update didn't match GitHub's checksum, so it wasn't installed.")
        }
        file
    }

    /** Opens Android's installer, which asks. The first time, Android wants permission for Pillowcast to install apps. */
    fun install() {
        val file = file ?: return
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !context.packageManager.canRequestPackageInstalls()) {
                open(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, "package:${context.packageName}".toUri()))
                return set(UpdatePhase.READY, "Allow Pillowcast to install apps in the screen that opened, then choose Install again.")
            }
            val uri = FileProvider.getUriForFile(context, "${context.packageName}.updates", file)
            open(Intent(Intent.ACTION_VIEW).setDataAndType(uri, "application/vnd.android.package-archive").addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION))
        } catch (_: ActivityNotFoundException) {
            set(UpdatePhase.FAILED, "Android's installer couldn't be opened.")
        }
    }

    private fun open(intent: Intent) = context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))

    companion object {
        const val ASSET = "Pillowcast-android.apk"

        /** Compares dotted version numbers: 1.10 is newer than 1.9, and 1.0 is the same as 1.0.0. */
        fun compareVersions(a: String, b: String): Int {
            fun parts(v: String) = v.trimStart('v', 'V').substringBefore("+").split(".").map { p -> p.takeWhile(Char::isDigit).toIntOrNull() ?: 0 }
            val x = parts(a)
            val y = parts(b)
            for (i in 0 until maxOf(x.size, y.size)) (x.getOrElse(i) { 0 }).compareTo(y.getOrElse(i) { 0 }).let { if (it != 0) return it }
            return 0
        }

        /** Reads GitHub's "latest release" answer. Null when it has no Android download. */
        fun parseRelease(json: JSONObject): UpdateRelease? {
            val tag = json.str("tag_name") ?: return null
            val asset = json.list("assets").firstOrNull { it.str("name") == ASSET } ?: return null
            return UpdateRelease(
                version = tag.trimStart('v', 'V'),
                download = asset.str("browser_download_url") ?: return null,
                sha256 = asset.str("digest")?.takeIf { it.startsWith("sha256:") }?.removePrefix("sha256:")?.lowercase(),
                notes = json.str("body")?.trim()?.ifEmpty { null },
            )
        }

        /** Markdown release notes as plain lines, with whether each is a heading. */
        fun noteLines(notes: String): List<Pair<String, Boolean>> = notes.lines().map { it.trim() }.filter { it.isNotEmpty() }.map { line ->
            val heading = line.startsWith("#")
            val text = when {
                heading -> line.trimStart('#').trim()
                line.startsWith("- ") || line.startsWith("* ") -> "•  ${line.drop(2)}"
                else -> line
            }
            text.replace(Regex("""\[([^\]]+)\]\([^)]*\)"""), "$1").replace("**", "").replace("`", "") to heading
        }
    }
}
