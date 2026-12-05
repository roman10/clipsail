package com.example.video_converter

import android.content.Intent
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.Direction
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.UiObject2
import androidx.test.uiautomator.Until
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.After
import org.junit.Test
import org.junit.Rule
import org.junit.rules.TestWatcher
import org.junit.runner.Description
import org.junit.runner.RunWith
import java.io.File

/** Exercises the real Storage Access Framework, viewer, and system share sheet. */
@RunWith(AndroidJUnit4::class)
class FileActionUiTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val device = UiDevice.getInstance(instrumentation)
    private val packageName = "com.example.video_converter"
    private val evidenceDirectory get() = File(instrumentation.targetContext.getExternalFilesDir(null),
        "phase0-file-actions").apply { mkdirs() }
    @get:Rule val evidence = object : TestWatcher() {
        override fun failed(error: Throwable, description: Description) {
            capture("failure-${description.methodName}")
            device.dumpWindowHierarchy(File(evidenceDirectory,
                "failure-${description.methodName}.xml"))
        }
    }

    @Before fun launch() {
        stopViewers()
        val context = instrumentation.targetContext
        val intent = context.packageManager.getLaunchIntentForPackage(packageName)!!
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
        context.startActivity(intent)
        assertTrue(device.wait(Until.hasObject(By.pkg(packageName)), 20_000))
    }

    @After fun stopViewers() {
        // These are the stock emulator's external players. Stop playback
        // between cases without clearing any of their data or app results.
        device.executeShellCommand("am force-stop com.google.android.apps.photos")
        device.executeShellCommand("am force-stop com.google.android.apps.youtube.music")
    }

    private fun button(label: String): UiObject2 {
        var node: UiObject2? = null
        repeat(8) {
            node = device.wait(Until.findObject(By.desc(label).enabled(true)), 2_000)
                ?: device.findObject(By.text(label).enabled(true))
            if (node != null) return node!!
            device.findObject(By.scrollable(true))?.scroll(Direction.DOWN, 0.65f)
                ?: device.swipe(device.displayWidth / 2, device.displayHeight * 3 / 4,
                    device.displayWidth / 2, device.displayHeight / 3, 25)
        }
        capture("missing-action")
        throw AssertionError("Missing action: $label")
    }

    private fun status(prefix: String) {
        assertTrue("Missing status: $prefix", device.wait(Until.hasObject(
            By.descStartsWith(prefix)), 30_000) || device.hasObject(By.textStartsWith(prefix)))
    }

    private fun capture(name: String) {
        device.takeScreenshot(File(evidenceDirectory, "$name.png"))
    }

    private fun save() {
        button("Save copy").click()
        val save = device.wait(Until.findObject(By.text("SAVE")), 15_000)
            ?: device.wait(Until.findObject(By.text("Save")), 5_000)
        assertNotNull("System save button missing", save)
        save!!.click()
        status("Saved copy verified.")
    }

    private fun resumeApp() {
        instrumentation.targetContext.startActivity(
            instrumentation.targetContext.packageManager.getLaunchIntentForPackage(packageName)!!
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT))
        assertTrue(device.wait(Until.hasObject(By.pkg(packageName)), 15_000))
    }

    @Test fun videoSaveOpenAndShare() {
        button("Load test video").click()
        button("Convert video").click()
        status("Conversion passed:")
        save()
        capture("video-copy-verified")
        button("Open saved copy").click()
        assertTrue("External viewer did not open", device.wait(Until.gone(By.pkg(packageName)), 15_000))
        device.findObject(By.text("Got it"))?.click()
        capture("external-video-viewer")
        device.pressBack()
        // A viewer may use Back to reveal controls or dismiss its onboarding.
        // Bring our task forward explicitly without clearing retained results.
        resumeApp()
        button("Share").click()
        assertTrue(device.wait(Until.gone(By.pkg(packageName)), 15_000))
        capture("video-system-share")
        device.pressBack()
        status("Share action handed to the system.")
    }

    @Test fun mp3SaveOpenAndCancelPicker() = audio("MP3")
    @Test fun m4aSaveOpenAndCancelPicker() = audio("M4A")
    @Test fun journalSaveAndCancelWithoutExternalViewer() = audio("MP3", openViewer = false)

    private fun audio(format: String, openViewer: Boolean = true) {
        button("Generate test WAV").click()
        button(format).click()
        button("Convert audio").click()
        status("Conversion passed:")
        save()
        capture("${format.lowercase()}-copy-verified")
        if (openViewer) {
            button("Open saved copy").click()
            assertTrue("External audio viewer did not open", device.wait(Until.gone(By.pkg(packageName)), 15_000))
            capture("external-${format.lowercase()}-viewer")
            resumeApp()
        }
        button("Save copy").click()
        assertTrue(device.wait(Until.hasObject(By.text("SAVE")), 15_000))
        device.pressBack()
        status("File action canceled.")
        assertTrue(button("Open result").isEnabled)
        capture("${format.lowercase()}-canceled-save-retained")
    }
}
