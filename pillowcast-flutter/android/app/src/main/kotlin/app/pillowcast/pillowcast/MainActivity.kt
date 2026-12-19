package app.pillowcast.pillowcast

import android.app.PictureInPictureParams
import android.app.UiModeManager
import android.content.Context
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.os.Build
import android.util.Rational
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var autoPip = false
    private var aspect = Rational(16, 9)

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "app.pillowcast/platform")
        channel = ch
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "isTV" -> result.success(isTV())
                "pipSupported" -> result.success(pipSupported())
                "enterPip" -> {
                    readAspect(call.argument<Number>("width"), call.argument<Number>("height"))
                    result.success(enterPip())
                }
                "setAutoPip" -> {
                    autoPip = call.argument<Boolean>("enabled") ?: false
                    readAspect(call.argument<Number>("width"), call.argument<Number>("height"))
                    applyParams()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun isTV(): Boolean {
        val ui = getSystemService(Context.UI_MODE_SERVICE) as? UiModeManager
        if (ui?.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION) return true
        return packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)
    }

    private fun pipSupported(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)

    private fun readAspect(w: Number?, h: Number?) {
        val width = w?.toInt() ?: 0
        val height = h?.toInt() ?: 0
        if (width <= 0 || height <= 0) return
        // Android refuses ratios outside 1:2.39 .. 2.39:1.
        val r = width.toDouble() / height
        aspect = when {
            r > 2.39 -> Rational(239, 100)
            r < 1 / 2.39 -> Rational(100, 239)
            else -> Rational(width, height)
        }
    }

    private fun params(): PictureInPictureParams? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return null
        val b = PictureInPictureParams.Builder().setAspectRatio(aspect)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            b.setAutoEnterEnabled(autoPip)
            b.setSeamlessResizeEnabled(true)
        }
        return b.build()
    }

    private fun applyParams() {
        if (!pipSupported()) return
        params()?.let { runCatching { setPictureInPictureParams(it) } }
    }

    private fun enterPip(): Boolean {
        if (!pipSupported()) return false
        val p = params() ?: return false
        return runCatching { enterPictureInPictureMode(p) }.getOrDefault(false)
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        channel?.invokeMethod("userLeaveHint", null)
        // Android 12+ enters on its own through setAutoEnterEnabled.
        if (autoPip && Build.VERSION.SDK_INT < Build.VERSION_CODES.S) enterPip()
    }

    override fun onPictureInPictureModeChanged(isInPictureInPictureMode: Boolean, newConfig: Configuration) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        channel?.invokeMethod("pipChanged", isInPictureInPictureMode)
    }
}
