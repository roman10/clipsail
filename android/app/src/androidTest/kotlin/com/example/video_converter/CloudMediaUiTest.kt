package com.example.video_converter

import android.content.Intent
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.*
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TestWatcher
import org.junit.runner.Description
import org.junit.runner.RunWith
import java.io.File
import java.security.MessageDigest

/** Explicit opt-in physical Google Drive qualification using synthetic media only.
 * A provider round trip does not establish completed server upload or cold download.
 */
@RunWith(AndroidJUnit4::class)
class CloudMediaUiTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context get() = instrumentation.targetContext
    private val device = UiDevice.getInstance(instrumentation)
    private val evidenceDirectory get() = File(context.getExternalFilesDir(null), "phase0-cloud").apply { mkdirs() }
    @get:Rule val evidence = object : TestWatcher() {
        override fun failed(error: Throwable, description: Description) {
            // Private local triage artifacts; never commit provider UI inventories.
            device.dumpWindowHierarchy(File(evidenceDirectory, "failure.xml"))
            device.takeScreenshot(File(evidenceDirectory, "failure.png"))
        }
    }
    @Before fun launch() {
        Configurator.getInstance().setWaitForIdleTimeout(1_000)
        assumeTrue("Run explicitly on the signed-in physical phone",
            InstrumentationRegistry.getArguments().getString("physicalCloud") == "true")
        context.startActivity(context.packageManager.getLaunchIntentForPackage(context.packageName)!!
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK))
        assertTrue(device.wait(Until.hasObject(By.desc("Select media").enabled(true)), 30_000))
    }
    private fun button(label: String): UiObject2 {
        device.findObject(By.scrollable(true))?.scroll(Direction.UP, 1f)
        repeat(10) {
            val node = device.findObject(By.desc(label).enabled(true)) ?: device.findObject(By.text(label).enabled(true))
            if (node != null) return node
            device.findObject(By.scrollable(true))?.scroll(Direction.DOWN, .6f)
        }
        throw AssertionError("Missing lab action: $label")
    }
    private fun status(prefix: String) {
        repeat(3) { device.findObject(By.scrollable(true))?.scroll(Direction.UP, 1f) }
        repeat(15) {
            if (device.wait(Until.hasObject(By.descStartsWith(prefix)), 5_000) ||
                device.hasObject(By.textStartsWith(prefix))) return
            device.findObject(By.scrollable(true))?.scroll(Direction.DOWN, .45f)
        }
        throw AssertionError("Missing status: $prefix")
    }
    private fun driveRoot() {
        val roots = device.wait(Until.findObject(By.desc("Show roots")), 10_000)
            ?: device.findObject(By.desc("Show navigation drawer"))
        assertNotNull("System file navigation unavailable", roots)
        roots!!.click()
        val rootList = device.findObject(By.res(java.util.regex.Pattern.compile(".*:id/roots_list")))
        repeat(3) { rootList?.scroll(Direction.UP, 1f) }
        val selector = By.text(java.util.regex.Pattern.compile("^(Google Drive|Drive)$"))
        assertTrue("Signed-in Google Drive root unavailable", device.wait(Until.hasObject(selector), 10_000))
        val account = InstrumentationRegistry.getArguments().getString("driveAccount")
            ?: throw AssertionError("Specify the user-selected Drive account")
        repeat(10) {
            val nodes = device.findObjects(selector).filter { title ->
                title.parent?.hasObject(By.text(account)) == true
            }
            assertTrue("User-selected Drive account is ambiguous", nodes.size <= 1)
            if (nodes.size == 1) {
                nodes.single().click(); device.waitForIdle(1_000)
                // Drive's account root is a virtual collection of My Drive,
                // Shared and Starred. Saving requires the writable My Drive.
                val personal = device.wait(Until.findObject(By.text("My Drive")), 10_000)
                assertNotNull("Drive personal storage unavailable", personal)
                personal!!.click(); device.waitForIdle(1_000); return
            }
            val list = device.findObject(By.res(java.util.regex.Pattern.compile(".*:id/roots_list")))
            assertNotNull("System provider navigation unavailable", list)
            // A false return means the end was reached, but the final scroll
            // may still have revealed the requested account. Recheck it.
            list!!.scroll(Direction.DOWN, .65f)
            device.waitForIdle(1_000)
        }
        throw AssertionError("User-selected Drive account root unavailable")
    }
    private fun imported(): Map<String, String> = File(context.filesDir, "inputs").listFiles().orEmpty()
        .filter { it.name.startsWith("import-") }.associate { directory ->
            directory.name to hash(File(directory, "source.media"))
        }
    private fun hash(file: File): String = MessageDigest.getInstance("SHA-256")
        .digest(file.readBytes()).joinToString("") { "%02x".format(it) }

    @Test fun driveProviderAvailableAndPickerCancellationIsSafe() {
        val before = imported()
        button("Select media").click(); driveRoot()
        repeat(5) {
            if (!device.hasObject(By.desc("Select media").enabled(true))) {
                device.pressBack()
                device.wait(Until.hasObject(By.desc("Select media").enabled(true)), 1_000)
            }
        }
        status("Import canceled.")
        assertEquals(before, imported())
        assertFalse(File(context.filesDir, "inputs").listFiles().orEmpty().any { it.name.startsWith("pending-import-") })
    }

    @Test fun syntheticVideoSaveAndImportRoundTrip() {
        val before = imported()
        button("Load test video").click()
        button("Convert video").click(); status("Conversion passed:")
        val record = File(context.filesDir, "jobs").listFiles().orEmpty()
            .filter { it.extension == "json" }.map { JSONObject(it.readText()) }
            .filter { it.optString("state") == "completed" }.maxByOrNull { it.getString("createdAt") }!!
        val result = File(context.filesDir, record.getString("resultPath"))
        val expected = hash(result)
        val filename = "VideoConverter-Phase0-${System.currentTimeMillis()}.mp4"
        button("Save copy").click(); driveRoot()
        val field = device.wait(Until.findObject(By.res("android:id/title").clazz("android.widget.EditText")), 5_000)
            ?: device.findObject(By.clazz("android.widget.EditText"))
        assertNotNull("Save filename field unavailable", field)
        field!!.text = filename
        val save = device.wait(Until.findObject(By.text(java.util.regex.Pattern.compile("^(SAVE|Save)$"))), 5_000)
        assertNotNull("System save action unavailable", save); assertTrue("Selected Drive folder is not writable", save!!.isEnabled); save.click()
        status("Saved copy verified.")
        assertEquals(expected, hash(result))
        button("Select media").click()
        // ACTION_OPEN_DOCUMENT should retain the same Drive location, but select
        // Drive explicitly so a local Recent entry cannot stand in for it.
        driveRoot()
        val search = device.findObject(By.desc("Search"))
        assertNotNull("Drive document search unavailable", search); search!!.click()
        val query = device.wait(Until.findObject(By.res(java.util.regex.Pattern.compile(".*:id/search_src_text"))), 5_000)
            ?: device.findObject(By.clazz("android.widget.AutoCompleteTextView"))
        assertNotNull(query); query!!.text = filename; device.pressEnter()
        // Scope identity checks to document results. The search field itself
        // contains the exact query and must never count as a matching file.
        val list = By.res(java.util.regex.Pattern.compile(".*:id/dir_list"))
        val title = By.text(filename).hasAncestor(list)
        val description = By.descContains(filename).hasAncestor(list)
        assertTrue("Exact synthetic Drive file unavailable",
            device.wait(Until.hasObject(title), 30_000) || device.hasObject(description))
        val matches = device.findObjects(title).ifEmpty { device.findObjects(description) }
        assertEquals("Refuse an ambiguous provider file selection", 1, matches.size)
        matches.single().click(); status("Imported copy verified and inspected.")
        val after = imported()
        assertEquals(1, (after.keys - before.keys).size)
        assertEquals(expected, after.getValue((after.keys - before.keys).single()))
        assertFalse(File(context.filesDir, "inputs").listFiles().orEmpty().any { it.name.startsWith("pending-import-") })
        button("Convert video").click(); status("Conversion passed:")
        // Only safe aggregate evidence is returned. Filename/URI/account stay
        // in private app/provider state and ignored local triage artifacts.
        File(evidenceDirectory, "roundtrip.json").writeText(JSONObject(mapOf(
            "provider" to "Google Drive", "synthetic" to true, "saveVerified" to true,
            "importMatchesSavedSource" to true, "reconversionPassed" to true,
            "coldDownloadQualified" to false, "serverUploadQualified" to false
        )).toString())
    }
}
