package app.pillowcast.pillowcast

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.Build
import android.os.SystemClock
import android.os.VibrationEffect
import android.os.Vibrator
import kotlin.math.sqrt

/// Listens for a deliberate shake while a sleep timer counts down, and answers with a short buzz.
class ShakeDetector(private val context: Context, private val onShake: () -> Unit) : SensorEventListener {
    private val sensors = context.getSystemService(Context.SENSOR_SERVICE) as SensorManager
    private var listening = false
    private val jolts = ArrayDeque<Long>()
    private var quietUntil = 0L

    fun listen(on: Boolean) {
        if (on == listening) return
        if (on) {
            val sensor = sensors.getDefaultSensor(Sensor.TYPE_ACCELEROMETER) ?: return
            listening = sensors.registerListener(this, sensor, SensorManager.SENSOR_DELAY_UI)
        } else {
            sensors.unregisterListener(this)
            listening = false
            jolts.clear()
        }
    }

    override fun onSensorChanged(event: SensorEvent) {
        val (x, y, z) = event.values
        val g = sqrt(x * x + y * y + z * z) / SensorManager.GRAVITY_EARTH
        val now = SystemClock.elapsedRealtime()
        // Rolling over or putting the phone down is one or two bumps; a shake is several in a row.
        if (g < 2.2f || now < quietUntil) return
        if (jolts.isNotEmpty() && now - jolts.last() < 100) return
        jolts.addLast(now)
        while (now - jolts.first() > 1200) jolts.removeFirst()
        if (jolts.size < 4) return
        jolts.clear()
        quietUntil = now + 3000
        buzz()
        onShake()
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}

    private fun buzz() {
        @Suppress("DEPRECATION")
        val vibrator = context.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator ?: return
        runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                vibrator.vibrate(VibrationEffect.createOneShot(120, VibrationEffect.DEFAULT_AMPLITUDE))
            } else {
                @Suppress("DEPRECATION") vibrator.vibrate(120)
            }
        }
    }
}
