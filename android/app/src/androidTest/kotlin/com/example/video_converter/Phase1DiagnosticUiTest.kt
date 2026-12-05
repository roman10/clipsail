package com.example.video_converter

import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.*
import org.junit.Assert.*
import java.io.File

/** Reuse exact reviewed-byte/save/cancel/share assertions through product Settings. */
class Phase1DiagnosticUiTest : DiagnosticUiTest() {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val device = UiDevice.getInstance(instrumentation)
    private val context get() = instrumentation.targetContext
    private fun action(label: String): UiObject2 {
        device.findObject(By.scrollable(true))?.scroll(Direction.UP,1f)
        repeat(16) {
            val item = device.wait(Until.findObject(By.descStartsWith(label).enabled(true).clickable(true)),1_000)
                ?: device.findObject(By.text(label).enabled(true).clickable(true))
            if (item != null) return item
            device.findObject(By.scrollable(true))?.scroll(Direction.DOWN,.45f)
        }
        throw AssertionError("Missing product help action: $label")
    }
    private fun status(prefix: String) {
        repeat(16) {
            if (device.wait(Until.hasObject(By.descStartsWith(prefix)),1_000) || device.hasObject(By.textStartsWith(prefix))) return
            device.findObject(By.scrollable(true))?.scroll(Direction.DOWN,.45f)
        }
        throw AssertionError("Missing product help text: $prefix")
    }
    override fun openPreview() {
        assertEquals("video_converter_phase1",device.executeShellCommand("getprop ro.boot.qemu.avd_name").trim())
        fun reports() = File(context.filesDir,"diagnostics").listFiles().orEmpty().map { it.name }.toSet()
        val before=reports()
        action("Settings").click(); action("Privacy").click()
        status("Processing stays on your device");device.pressBack()
        action("Help and support").click(); status("hello@clipsail.app");status("Publisher: roman10");status("Version ")
        val evidence=File(context.getExternalFilesDir(null),"phase1-support").apply { mkdirs() }
        device.takeScreenshot(File(evidence,"help-contact.png"))
        action("Create support report").click()
        assertTrue(device.wait(Until.hasObject(By.clazz("android.widget.EditText")),20_000))
        assertEquals("Preview must not create an exported report",before,reports())
    }
}
