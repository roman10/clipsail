package com.example.video_converter

import android.content.Intent
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.*
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.security.MessageDigest

@RunWith(AndroidJUnit4::class)
open class DiagnosticUiTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context get() = instrumentation.targetContext
    private val device = UiDevice.getInstance(instrumentation)
    private val reviewed = " {\n  \"reviewed\": \"妈妈\", \"keep\": true\n}\n"
    @Before fun launch() {
        Configurator.getInstance().setWaitForIdleTimeout(1_000)
        context.startActivity(context.packageManager.getLaunchIntentForPackage(context.packageName)!!
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK))
        openPreview()
        assertTrue(device.wait(Until.hasObject(By.clazz("android.widget.EditText")), 10_000))
        val generated = device.findObject(By.clazz("android.widget.EditText"))!!
        assertFalse(generated.text.contains("content://")); assertFalse(generated.text.contains("/data/"))
        button("Clear report").click()
        val editor = device.findObject(By.clazz("android.widget.EditText"))!!
        // Flutter exposes SET_TEXT to accessibility only for a focused editor.
        editor.click(); device.waitForIdle(1_000)
        editor.text = reviewed; device.waitForIdle(1_000)
        if (device.hasObject(By.pkg("com.google.android.inputmethod.latin"))) device.pressBack()
        device.waitForIdle(1_000)
        assertEquals("Preview did not retain exact reviewed text", reviewed,
            device.findObject(By.clazz("android.widget.EditText"))!!.text)

    }
    protected open fun openPreview() {
        val action = device.wait(Until.findObject(By.desc("Diagnostic report").enabled(true)), 30_000)
        assertNotNull("Diagnostic preview action unavailable", action); action!!.click()
    }
    private fun button(label: String): UiObject2 {
        repeat(3) { device.findObject(By.scrollable(true))?.scroll(Direction.UP, 1f) }
        repeat(8) {
            val action = device.findObject(By.desc(label).enabled(true)) ?: device.findObject(By.text(label).enabled(true))
            if (action != null) return action
            device.findObject(By.scrollable(true))?.scroll(Direction.DOWN, .4f)
        }
        throw AssertionError("Missing report action: $label")
    }
    private fun status(prefix: String) {
        repeat(3) { device.findObject(By.scrollable(true))?.scroll(Direction.UP, 1f) }
        repeat(10) {
            if (device.wait(Until.hasObject(By.descStartsWith(prefix)), 1_000) || device.hasObject(By.textStartsWith(prefix))) return
            device.findObject(By.scrollable(true))?.scroll(Direction.DOWN, .4f)
        }
        throw AssertionError("Missing report status: $prefix")
    }
    private fun click(selector: BySelector) {
        repeat(5) {
            device.waitForIdle(1_000)
            val node = device.wait(Until.findObject(selector), 3_000)
            if (node != null) try { node.click(); return } catch (_: StaleObjectException) { }
        }
        throw AssertionError("System report action unavailable: $selector")
    }
    private fun latest(): Pair<File, JSONObject> {
        val dir = File(context.filesDir, "diagnostics").listFiles().orEmpty()
            .filter { it.name.startsWith("report-") }.maxByOrNull { it.name }!!
        return dir to JSONObject(File(dir, "report.json").readText())
    }
    @Test fun reviewedReportIsSavedExactlyAndCanBeChecked() {
        button("Save reviewed report").click()
        val roots = device.wait(Until.findObject(By.desc("Show roots")), 10_000)
            ?: device.findObject(By.desc("Show navigation drawer"))
        assertNotNull(roots); roots!!.click()
        click(By.res("android:id/title").text("Downloads").hasAncestor(
            By.res(java.util.regex.Pattern.compile(".*:id/roots_list"))))
        val save = device.wait(Until.findObject(By.text("SAVE").enabled(true)), 5_000)
            ?: device.findObject(By.text("Save").enabled(true))
        assertNotNull(save); save!!.click()
        status("Report saved and verified.")
        val (dir, metadata) = latest()
        assertEquals("saved", metadata.getString("state"))
        val bytes = File(dir,"diagnostics.json").readBytes()
        assertArrayEquals(reviewed.toByteArray(Charsets.UTF_8), bytes)
        val journal = JSONObject(File(context.filesDir,"export-journal/${metadata.getString("id")}.json").readText())
        val saved = context.contentResolver.openInputStream(android.net.Uri.parse(journal.getString("destination")))!!.use { it.readBytes() }
        assertArrayEquals(bytes,saved)
        assertEquals(metadata.getString("sha256"), MessageDigest.getInstance("SHA-256").digest(saved).joinToString("") { "%02x".format(it) })
        button("Check saved report") // reveal the current report row
        click(By.res("check-report-${metadata.getString("id")}"))
        status("Earlier report copy verified.")
    }
    @Test fun canceledSaveAndShareKeepReviewedSource() {
        button("Save reviewed report").click()
        assertTrue(device.wait(Until.hasObject(By.text("SAVE")), 10_000) || device.hasObject(By.text("Save")))
        repeat(5) {
            if (!device.hasObject(By.desc("Save reviewed report").enabled(true))) {
                device.pressBack(); device.wait(Until.hasObject(By.desc("Save reviewed report").enabled(true)), 1_000)
            }
        }
        status("Report action canceled.")
        val (dir, metadata) = latest()
        assertEquals("canceled", metadata.getString("state"))
        assertEquals(reviewed, File(dir,"diagnostics.json").readText())
        button("Share reviewed report").click()
        assertTrue(device.wait(Until.gone(By.pkg(context.packageName)), 10_000))
        device.pressBack(); status("Reviewed report handed to the system share sheet.")
        val (shared, _) = latest(); assertEquals(reviewed,File(shared,"diagnostics.json").readText())
    }
}
