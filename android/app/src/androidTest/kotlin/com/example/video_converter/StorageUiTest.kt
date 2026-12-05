package com.example.video_converter

import android.content.Intent
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.*
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.security.MessageDigest

@RunWith(AndroidJUnit4::class)
class StorageUiTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context get() = instrumentation.targetContext
    private val device = UiDevice.getInstance(instrumentation)
    private fun hash(file: File) = MessageDigest.getInstance("SHA-256").digest(file.readBytes()).toList()
    private fun button(label: String): UiObject2 {
        repeat(3) { device.findObject(By.scrollable(true))?.scroll(Direction.UP, 1f) }
        repeat(12) {
            val action = device.findObject(By.desc(label).enabled(true)) ?: device.findObject(By.text(label).enabled(true))
            if (action != null) return action
            device.findObject(By.scrollable(true))?.scroll(Direction.DOWN, .4f)
        }
        throw AssertionError("Missing storage action: $label")
    }
    private fun status(prefix: String) {
        repeat(3) { device.findObject(By.scrollable(true))?.scroll(Direction.UP, 1f) }
        repeat(15) {
            if (device.wait(Until.hasObject(By.descStartsWith(prefix)), 1_000) || device.hasObject(By.textStartsWith(prefix))) return
            device.findObject(By.scrollable(true))?.scroll(Direction.DOWN, .5f)
        }
        throw AssertionError("Missing storage state: $prefix")
    }
    private fun protectedFiles(): Map<String, List<Byte>> = listOf("jobs", "results", "export-journal", "diagnostics")
        .flatMap { File(context.filesDir, it).walkTopDown().filter { f -> f.isFile }.toList() }
        .associate { it.relativeTo(context.filesDir).path to hash(it) }
    @Test fun reviewedCleanupPreservesSelectedInputAndSavedArtifacts() {
        Configurator.getInstance().setWaitForIdleTimeout(1_000)
        context.startActivity(context.packageManager.getLaunchIntentForPackage(context.packageName)!!
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK))
        assertNotNull(device.wait(Until.findObject(By.desc("App storage").enabled(true)), 30_000))
        val protected = protectedFiles()
        val inputs = File(context.filesDir,"inputs")
        val before = inputs.listFiles().orEmpty().map { it.name }.toSet()
        button("Generate test WAV").click(); status("Media inspected. Ready to convert.")
        val added = inputs.listFiles().orEmpty().filter { it.name.startsWith("tone-") && it.name !in before }
        assertEquals("Expected exactly one current selected tone", 1, added.size)
        val selected = File(added.single(), "synthetic tone.wav"); val selectedHash = hash(selected)
        button("App storage").click(); status("Storage checked.")
        button("Clear unused temporary copies").click()
        val keep = device.wait(Until.findObject(By.desc("Keep copies").enabled(true)), 10_000)
        assertNotNull(keep); keep!!.click()
        assertEquals(protected, protectedFiles()); assertEquals(selectedHash, hash(selected))
        button("Clear unused temporary copies").click()
        val confirm = device.wait(Until.findObject(By.desc("Clear copies").enabled(true)), 10_000)
        assertNotNull(confirm); confirm!!.click(); status("Cleared ")
        assertEquals(protected, protectedFiles()); assertEquals(selectedHash, hash(selected))
        assertTrue(File(context.filesDir,"maintenance-trash").listFiles().orEmpty().isEmpty())
    }
}
