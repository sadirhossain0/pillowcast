package app.pillowcast.pillowcast

import android.app.Application
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf

/** Android ends an app whose service is started and goes away without having shown its notification. */
@RunWith(RobolectricTestRunner::class)
class ServiceTest {
    private val context: Application = RuntimeEnvironment.getApplication()
    private val state = PlaybackService.State("Sleepy Hollow Lane", "Crickets", playing = true, busy = true, positionMs = 0, durationMs = 40_000, timerActive = false)
    private val android = shadowOf(context)

    private fun update(title: String = state.title) = assertTrue(PlaybackService.update(context, state.copy(title = title)))

    @Test
    fun `stopping it while it starts still shows the notification first`() {
        update()
        val service = Robolectric.buildService(PlaybackService::class.java, android.nextStartedService).create()
        PlaybackService.stop(context)
        assertNull("stopped too soon", android.nextStoppedService)
        service.startCommand(0, 1)
        assertNotNull(shadowOf(service.get()).lastForegroundNotification)
        assertTrue(shadowOf(service.get()).isStoppedBySelf)
        service.destroy()
        assertFalse(PlaybackService.isRunning)
    }

    @Test
    fun `playing again while the last one is going away starts a new one`() {
        update("One")
        val first = Robolectric.buildService(PlaybackService::class.java, android.nextStartedService).create().startCommand(0, 1)
        PlaybackService.stop(context)
        assertNotNull(android.nextStoppedService)
        update("Two")
        val second = Robolectric.buildService(PlaybackService::class.java, android.nextStartedService)
        first.destroy()
        second.create().startCommand(0, 1)
        assertTrue(PlaybackService.isRunning)
        assertEquals("Two", shadowOf(second.get()).lastForegroundNotification.extras.getString("android.title"))
        PlaybackService.stop(context)
        assertNotNull(android.nextStoppedService)
        second.destroy()
    }
}
