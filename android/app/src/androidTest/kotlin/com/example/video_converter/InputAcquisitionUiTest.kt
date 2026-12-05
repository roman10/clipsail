package com.example.video_converter

import android.content.Intent
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.*
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.Rule
import org.junit.rules.TestWatcher
import org.junit.runner.Description
import org.junit.runner.RunWith
import java.io.File
import java.security.MessageDigest

@RunWith(AndroidJUnit4::class)
class InputAcquisitionUiTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val device = UiDevice.getInstance(instrumentation)
    private val context get() = instrumentation.targetContext
    @get:Rule val evidence = object : TestWatcher() {
        override fun failed(error: Throwable, description: Description) {
            val directory = File(context.getExternalFilesDir(null), "phase0-input-actions").apply { mkdirs() }
            device.dumpWindowHierarchy(File(directory, "failure-${description.methodName}.xml"))
            device.takeScreenshot(File(directory, "failure-${description.methodName}.png"))
        }
    }
    @Before fun launch() {
        context.startActivity(context.packageManager.getLaunchIntentForPackage(context.packageName)!!
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK))
        assertTrue(device.wait(Until.hasObject(By.pkg(context.packageName)), 30_000))
        assertTrue(device.wait(Until.hasObject(By.desc("Select media").enabled(true)), 30_000))
    }
    private fun button(label: String): UiObject2 {
        device.findObject(By.scrollable(true))?.scroll(Direction.UP, 1f)
        repeat(8) {
            val node = device.findObject(By.desc(label).enabled(true)) ?: device.findObject(By.text(label).enabled(true))
            if (node != null) return node
            device.findObject(By.scrollable(true))?.scroll(Direction.DOWN, .6f)
        }
        throw AssertionError("Missing action: $label")
    }
    private fun status(prefix: String) {
        repeat(10) {
            if (device.wait(Until.hasObject(By.descStartsWith(prefix)), 3_000) ||
                device.hasObject(By.textStartsWith(prefix))) return
            // The physical phone's display/font scale leaves status below the
            // viewport. Scroll the actual lab instead of treating absence from
            // the accessibility tree as an import failure.
            device.findObject(By.scrollable(true))?.scroll(Direction.DOWN, .45f)
        }
        throw AssertionError("Missing status: $prefix")
    }
    private fun select(name: String) {
        button("Select media").click()
        val roots = device.wait(Until.findObject(By.desc("Show roots")), 10_000)
            ?: device.findObject(By.desc("Show navigation drawer"))
        roots?.click()
        click(By.res("android:id/title").text("Converter test media").hasAncestor(By.res("com.google.android.documentsui:id/roots_list")))
        if (!device.wait(Until.hasObject(By.text(name)), 1_000)) {
            device.findObject(By.res("com.google.android.documentsui:id/dir_list"))?.scroll(Direction.UP, 1f)
            for (i in 0..4) {
                if (device.wait(Until.hasObject(By.text(name)), 1_000)) break
                device.findObject(By.res("com.google.android.documentsui:id/dir_list"))?.scroll(Direction.DOWN, .5f)
            }
        }
        click(By.text(name))
    }
    private fun click(selector: BySelector) {
        repeat(5) {
            device.waitForIdle(1_000)
            val node = device.wait(Until.findObject(selector), 5_000)
            if (node != null) try { node.click(); return } catch (_: StaleObjectException) {}
        }
        throw AssertionError("Document picker item unavailable: $selector")
    }
    private fun fingerprints(): Map<String, String> {
        val files = File(context.filesDir, "inputs").listFiles().orEmpty().filter { it.name.startsWith("import-") }
        return files.associate { directory ->
            val file = File(directory, "source.media")
            val digest = MessageDigest.getInstance("SHA-256")
            file.inputStream().use { input ->
                val buffer = ByteArray(256 * 1024)
                while (true) {
                    val count = input.read(buffer); if (count < 0) break
                    digest.update(buffer, 0, count)
                }
            }
            directory.name to digest.digest().joinToString("") { "%02x".format(it) }
        }
    }
    private fun assertNoPartial() {
        assertFalse(File(context.filesDir, "inputs").listFiles().orEmpty().any { it.name.startsWith("pending-import-") })
    }
    private fun limitStatus(prefix: String) {
        repeat(90) {
            if (device.wait(Until.hasObject(By.descStartsWith(prefix)), 2_000) ||
                device.hasObject(By.textStartsWith(prefix))) return
            device.findObject(By.scrollable(true))?.scroll(Direction.DOWN, .3f)
        }
        throw AssertionError("Import limit outcome missing: $prefix")
    }
    private fun limitEvidence(name: String, value: org.json.JSONObject) {
        val run = InstrumentationRegistry.getArguments().getString("inputLimitsRun")!!
        require(run.matches(Regex("[a-f0-9]{32}")))
        val folder = File(context.filesDir, "phase0-input-limits/$run").apply { check(mkdirs() || isDirectory) }
        val file = File(folder, "$name.json"); check(!file.exists())
        file.writeText(value.toString())
    }
    @Test fun oversizedImportsRejectKnownUnknownAndUnderstatedLengths() {
        org.junit.Assume.assumeTrue(InstrumentationRegistry.getArguments().getString("inputLimitsRun")?.matches(Regex("[a-f0-9]{32}")) == true)
        val before = fingerprints()
        for (name in listOf("10 Known oversized.mp4", "11 Unknown oversized.mp4", "13 Understated oversized.mp4")) {
            select(name)
            limitStatus("Choose a file no larger than 500 MB")
            assertEquals(before, fingerprints()); assertNoPartial()
        }
        limitEvidence("oversized", org.json.JSONObject().put("rejectedCases", 3)
            .put("committedInputsUnchanged", true).put("pendingInputsAbsent", true))
    }
    @Test fun exactByteLimitStagesAndVerifiesWithoutEncoding() {
        org.junit.Assume.assumeTrue(InstrumentationRegistry.getArguments().getString("inputLimitsRun")?.matches(Regex("[a-f0-9]{32}")) == true)
        val before = fingerprints()
        select("12 Exact limit.mp4")
        limitStatus("Imported copy verified and inspected.")
        val after = fingerprints()
        assertEquals(before, after.filterKeys { it in before })
        val added = (after.keys - before.keys).single()
        val source = File(context.filesDir, "inputs/$added/source.media")
        assertEquals(500_000_000L, source.length()); assertNoPartial()
        limitEvidence("exact", org.json.JSONObject().put("input", added)
            .put("bytes", source.length()).put("sha256", after.getValue(added))
            .put("committedInputsUnchanged", true).put("pendingInputsAbsent", true))
    }
    @Test fun localAndUnknownLengthCopiesAreExactAndConvertible() {
        val expected = context.assets.open("flutter_assets/assets/fixtures/landscape.mp4").use { input ->
            MessageDigest.getInstance("SHA-256").digest(input.readBytes()).joinToString("") { "%02x".format(it) }
        }
        for (name in listOf("01 Local video.mp4", "02 Unknown length.mp4")) {
            val before = fingerprints().keys
            select(name); status("Imported copy verified and inspected.")
            val after = fingerprints()
            assertEquals(1, (after.keys - before).size)
            assertEquals(expected, after.getValue((after.keys - before).single()))
            assertNoPartial()
        }
        button("Convert video").click(); status("Conversion passed:")
    }
    @Test fun photosCopyIsExactAndConvertible() {
        val before = fingerprints().keys
        button("Select video from Photos").click()
        val selector = By.desc(java.util.regex.Pattern.compile("Video taken on .* with duration 00:03"))
        assertTrue(device.wait(Until.hasObject(selector), 15_000))
        assertEquals("Use the isolated emulator with one synthetic three-second video", 1, device.findObjects(selector).size)
        click(selector)
        status("Imported copy verified and inspected.")
        val after = fingerprints()
        val expected = context.assets.open("flutter_assets/assets/fixtures/landscape.mp4").use {
            MessageDigest.getInstance("SHA-256").digest(it.readBytes()).joinToString("") { b -> "%02x".format(b) }
        }
        assertEquals(1, (after.keys - before).size)
        assertEquals(expected, after.getValue((after.keys - before).single()))
        assertNoPartial()
        button("Convert video").click(); status("Conversion passed:")
    }
    @Test fun providerFailuresNeverPublishOrReplaceAnInput() {
        val before = fingerprints()
        for ((name, message) in listOf("04 Access revoked.mp4" to "Access to the selected media was denied.",
            "05 Unavailable.mp4" to "The selected media is unavailable.", "06 Short read.mp4" to "The source changed")) {
            select(name); status(message)
            assertEquals(before, fingerprints()); assertNoPartial()
        }
    }
    @Test fun cancellationStopsASlowPipeAndPreservesEarlierInputs() {
        val before = fingerprints()
        select("03 Slow stream.mp4")
        assertTrue(device.wait(Until.hasObject(By.desc(java.util.regex.Pattern.compile("Importing [1-9][0-9]* bytes.*"))), 15_000))
        button("Cancel import").click(); status("Import canceled.")
        assertEquals(before, fingerprints()); assertNoPartial()
        val counters = File(context.filesDir, "input-provider-cancellations.txt")
        assertTrue("Provider did not observe interrupted I/O", counters.exists() && counters.readText().toInt() > 0)
    }
    @Test fun canceledPickerLeavesImportedMediaIntact() {
        val before = fingerprints()
        button("Select media").click()
        assertTrue(device.wait(Until.hasObject(By.pkg("com.google.android.documentsui")), 10_000) ||
            device.hasObject(By.pkg("com.android.documentsui")))
        device.pressBack(); status("Import canceled.")
        assertEquals(before, fingerprints()); assertNoPartial()
    }
}
