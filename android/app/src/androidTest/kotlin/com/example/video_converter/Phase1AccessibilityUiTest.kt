package com.example.video_converter

import android.content.Intent
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.*
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/** Read-only product navigation on the owned Phase 1 AVD; no media picker actions. */
@RunWith(AndroidJUnit4::class)
class Phase1AccessibilityUiTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context get() = instrumentation.targetContext
    private val device = UiDevice.getInstance(instrumentation)
    private val evidence get() = File(context.getExternalFilesDir(null), "phase1-accessibility").apply { mkdirs() }
    private fun button(label: String, requireButtonRole: Boolean = false): UiObject2 {
        device.findObject(By.scrollable(true))?.scroll(Direction.UP, 1f)
        repeat(24) {
            val selector = if (requireButtonRole) By.clazz("android.widget.Button").descStartsWith(label) else By.descStartsWith(label)
            val node = device.wait(Until.findObject(selector.enabled(true)), 500)
            if (node != null && node.isClickable) {
                val bounds = node.visibleBounds
                val density = context.resources.displayMetrics.density
                // Flutter exposes lazily built targets before their entire
                // bounds enter the viewport. Reveal them before measuring.
                if (bounds.height() / density >= 47.5 && bounds.width() / density >= 47.5) return node
            }
            device.findObject(By.scrollable(true))?.scroll(Direction.DOWN, .55f)
        }
        throw AssertionError("Missing accessible button: $label")
    }
    private fun text(prefix: String) {
        repeat(24) {
            if (device.wait(Until.hasObject(By.descStartsWith(prefix)), 500) || device.hasObject(By.textStartsWith(prefix))) return
            device.findObject(By.scrollable(true))?.scroll(Direction.DOWN, .5f)
        }
        throw AssertionError("Missing readable status: $prefix")
    }
    @Test fun navigationRolesAndContactTargets() {
        assertEquals("video_converter_phase1", device.executeShellCommand("getprop ro.boot.qemu.avd_name").trim())
        device.pressHome()
        context.startActivity(context.packageManager.getLaunchIntentForPackage(context.packageName)!!
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK))
        try {
            // First-run Home: one identified row per task (NativeUiIds.homeTask), then that task's source page.
            for ((id, task) in listOf("video" to "Convert to MP4", "compress" to "Make smaller", "audio" to "Extract audio")) {
                assertTrue("Missing Home task row: $id", device.wait(Until.hasObject(By.res("clipsail.home.task.id-$id")), 30_000))
                var navigated = false
                repeat(3) {
                    if (!navigated) {
                        button(task, true).click()
                        navigated = device.wait(Until.hasObject(By.res("clipsail.route.source")), 3_000)
                            && device.hasObject(By.descStartsWith("Choose your file."))
                    }
                }
                assertTrue("Task did not open its source page: $task", navigated)
                assertTrue("Source did not finish loading", device.wait(Until.hasObject(By.descStartsWith("Photos & videos")), 60_000))
                button("Photos & videos", true)
                button("Files", true)
                device.takeScreenshot(File(evidence, "source-${task.take(7)}.png"))
                device.pressBack()
            }
            button("Settings").click()
            button("Privacy").click(); text("Processing stays on your device")
            device.pressBack()
            button("Contact support").click()
            repeat(24) {
                val contact = device.findObject(By.res("support-contact-email"))
                if (contact != null && contact.visibleBounds.height() / context.resources.displayMetrics.density >= 47.5) {
                    assertTrue("Selectable contact target too short", contact.visibleBounds.height() / context.resources.displayMetrics.density >= 47.5)
                    text("hello@clipsail.app")
                    device.takeScreenshot(File(evidence, "help-contact.png"))
                    return
                }
                device.findObject(By.scrollable(true))?.scroll(Direction.DOWN, .5f)
            }
            throw AssertionError("Support email missing")
        } finally {
            device.dumpWindowHierarchy(File(evidence, "final-tree.xml"))
            device.takeScreenshot(File(evidence, "final-screen.png"))
        }
    }
}
