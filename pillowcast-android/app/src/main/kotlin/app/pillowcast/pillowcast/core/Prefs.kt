package app.pillowcast.pillowcast.core

import android.content.Context
import android.content.SharedPreferences
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import androidx.compose.runtime.mutableStateMapOf
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** Settings. Screens that read one are drawn again when it changes. */
object Prefs {
    const val QUALITY = "streamQuality"
    const val AUTOPLAY = "autoplayNext"
    const val SLEEP_FADE = "sleepFadeOut"
    const val SLEEP_FADE_MINUTES = "sleepFadeMinutes"
    const val AUTO_SKIP_INTRO = "autoSkipIntro"
    const val AUTO_SKIP_CREDITS = "autoSkipCredits"
    const val BACKGROUND_PLAYBACK = "backgroundPlayback"
    const val SHAKE_TO_SNOOZE = "shakeToSnooze"
    const val STILL_WATCHING = "stillWatchingMinutes"
    const val BEDTIME_LOOK = "bedtimeLook"
    const val SLEPT_THROUGH = "sleptThroughEpisodes"
    const val AUTO_PIP = "autoPictureInPicture"
    const val MIX_MINUTES = "sleepMixMinutes"
    const val MIX_WATCHED_ONLY = "sleepMixWatchedOnly"
    const val HARDWARE_VIDEO = "hardwareVideo"
    const val AUTO_UPDATE = "updateAutomatically"
    const val SUBTITLE_SIZE = "subtitleSize"
    const val SUBTITLE_BACKGROUND = "subtitleBackground"
    const val HIDE_SUBTITLES = "hideSubtitlesWhenSleeping"
    const val GO_TO_SLEEP_MINUTES = "goToSleepMinutes"
    const val GO_TO_SLEEP_DIMS = "goToSleepDimsScreen"
    const val DID_BEDTIME_SETUP = "didBedtimeSetup"
    const val LOOK = "look"

    private val defaults = mapOf<String, Any>(
        QUALITY to "original",
        AUTOPLAY to true,
        SLEEP_FADE to true,
        SLEEP_FADE_MINUTES to 3,
        AUTO_SKIP_INTRO to true,
        AUTO_SKIP_CREDITS to true,
        BACKGROUND_PLAYBACK to true,
        SHAKE_TO_SNOOZE to true,
        STILL_WATCHING to 60,
        BEDTIME_LOOK to true,
        SLEPT_THROUGH to "ask",
        AUTO_PIP to true,
        MIX_MINUTES to 60,
        MIX_WATCHED_ONLY to true,
        HARDWARE_VIDEO to true,
        AUTO_UPDATE to true,
        SUBTITLE_SIZE to 100,
        SUBTITLE_BACKGROUND to "shadow",
        GO_TO_SLEEP_MINUTES to 60,
        LOOK to "sidebar",
    )

    private lateinit var store: SharedPreferences
    private val values = mutableStateMapOf<String, Any>()

    fun load(context: Context) {
        store = context.getSharedPreferences("pillowcast", Context.MODE_PRIVATE)
        if (!store.getBoolean("movedFromFlutter", false)) moveFromFlutter(context)
        values.clear()
        store.all.forEach { (key, value) -> if (value != null) values[key] = value }
    }

    /** The app before this one kept its settings, Sleep Mix and sleep journal in its own file. */
    private fun moveFromFlutter(context: Context) {
        val old = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        store.edit().apply {
            for ((name, value) in old.all) {
                val key = name.removePrefix("flutter.")
                when (value) {
                    is Boolean -> putBoolean(key, value)
                    is Long -> putInt(key, value.toInt())
                    is Int -> putInt(key, value)
                    // Decimal numbers and lists are written as marked text; none of them are needed here.
                    is String -> if (!value.startsWith("VGhpcyBpcyB0aGUg")) putString(key, value)
                }
            }
            putBoolean("movedFromFlutter", true)
        }.apply()
    }

    fun bool(key: String): Boolean = values[key] as? Boolean ?: defaults[key] as? Boolean ?: false
    fun int(key: String): Int = values[key] as? Int ?: defaults[key] as? Int ?: 0
    fun string(key: String): String = stringOrNull(key) ?: defaults[key] as? String ?: ""
    fun stringOrNull(key: String): String? = values[key] as? String

    fun set(key: String, value: Boolean) {
        values[key] = value
        store.edit().putBoolean(key, value).apply()
    }

    fun set(key: String, value: Int) {
        values[key] = value
        store.edit().putInt(key, value).apply()
    }

    fun set(key: String, value: String) {
        values[key] = value
        store.edit().putString(key, value).apply()
    }

    fun remove(key: String) {
        values.remove(key)
        store.edit().remove(key).apply()
    }
}

/** The Plex sign-in, encrypted with a key that stays in Android's keystore. */
interface SecretStore {
    fun read(key: String): String?
    fun write(key: String, value: String)
    fun delete(key: String)
}

class KeystoreSecrets(context: Context) : SecretStore {
    private val store = context.getSharedPreferences("pillowcast_secrets", Context.MODE_PRIVATE)

    private fun secretKey(): SecretKey {
        val keys = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (keys.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        val spec = KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .build()
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply { init(spec) }.generateKey()
    }

    override fun read(key: String): String? = runCatching {
        val bytes = Base64.decode(store.getString(key, null) ?: return null, Base64.NO_WRAP)
        val cipher = Cipher.getInstance(TRANSFORM)
        cipher.init(Cipher.DECRYPT_MODE, secretKey(), GCMParameterSpec(128, bytes, 0, IV))
        String(cipher.doFinal(bytes, IV, bytes.size - IV))
    }.getOrNull()

    override fun write(key: String, value: String) {
        val cipher = Cipher.getInstance(TRANSFORM)
        cipher.init(Cipher.ENCRYPT_MODE, secretKey())
        val bytes = cipher.iv + cipher.doFinal(value.toByteArray())
        store.edit().putString(key, Base64.encodeToString(bytes, Base64.NO_WRAP)).apply()
    }

    override fun delete(key: String) = store.edit().remove(key).apply()

    private companion object {
        const val ALIAS = "pillowcast"
        const val TRANSFORM = "AES/GCM/NoPadding"
        const val IV = 12
    }
}
