package com.example.video_converter

import android.content.Intent
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.*
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

/** The host deliberately kills this instrumentation with the actual app at a
 * persisted native boundary. Its crashed runner is not a passing test result. */
@RunWith(AndroidJUnit4::class)
class InputRecoveryUiTest {
    @Test fun armNativeBoundary() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val context = instrumentation.targetContext
        val device = UiDevice.getInstance(instrumentation)
        val phase = InstrumentationRegistry.getArguments().getString("phase")!!
        require(phase in listOf("baseline", "picker", "writing", "verified", "committed"))
        context.startActivity(context.packageManager.getLaunchIntentForPackage(context.packageName)!!
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK))
        fun click(selector: BySelector) {
            repeat(5) {
                device.waitForIdle(1_000)
                val node = device.wait(Until.findObject(selector), 5_000)
                if (node != null) try { node.click(); return } catch (_: StaleObjectException) {}
            }
            throw AssertionError("Synthetic import action unavailable: $selector")
        }
        click(By.desc(if (phase == "baseline") "Import baseline" else "Import test: $phase").enabled(true))
        assertTrue(device.wait(Until.hasObject(By.pkg("com.google.android.documentsui")), 15_000))
        if (phase != "picker") {
            val roots = device.wait(Until.findObject(By.desc("Show roots")), 10_000)
                ?: device.findObject(By.desc("Show navigation drawer"))
            roots?.click()
            click(By.res("android:id/title").text("Converter test media")
                .hasAncestor(By.res("com.google.android.documentsui:id/roots_list")))
            for (i in 0..4) {
                if (device.wait(Until.hasObject(By.text("07 Recovery video.mp4")), 1_000)) break
                device.findObject(By.res("com.google.android.documentsui:id/dir_list"))?.scroll(Direction.DOWN, .5f)
            }
            click(By.text("07 Recovery video.mp4"))
        }
        if (phase == "baseline") {
            assertTrue(device.wait(Until.hasObject(By.desc("Baseline import verified")), 20_000))
        } else {
            val marker = java.io.File(context.filesDir, "phase0-input-harness/ui-ready-$phase.json")
            marker.writeText("{\"phase\":\"$phase\"}")
            // Host waits for the flushed native marker, reads the actual
            // pending/committed bytes, then force-stops this real process.
            java.util.concurrent.CountDownLatch(1).await(50, java.util.concurrent.TimeUnit.SECONDS)
            fail("Host missed the native input boundary")
        }
    }
}
