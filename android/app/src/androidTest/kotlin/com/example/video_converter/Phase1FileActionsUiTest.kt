package com.example.video_converter

import android.content.Intent
import android.content.ContentValues
import android.provider.MediaStore
import androidx.test.runner.lifecycle.ActivityLifecycleMonitorRegistry
import androidx.test.runner.lifecycle.Stage
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.nio.ByteBuffer
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import android.net.Uri
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.*
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TestWatcher
import org.junit.runner.Description
import org.junit.runner.RunWith
import java.io.File
import java.io.InputStream
import java.security.MessageDigest

/** Product UI with synthetic media only; run on the dedicated Phase 1 AVD. */
@RunWith(AndroidJUnit4::class)
class Phase1FileActionsUiTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val device = UiDevice.getInstance(instrumentation)
    private val context get() = instrumentation.targetContext
    private val evidence get() = File(context.getExternalFilesDir(null), "phase1-file-actions").apply { mkdirs() }
    @get:Rule val screenshots = object : TestWatcher() {
        override fun failed(error: Throwable, description: Description) {
            device.dumpWindowHierarchy(File(evidence, "failure.xml"))
            device.takeScreenshot(File(evidence, "failure.png"))
        }
    }
    @Before fun launch() {
        assertEquals("Only use the owned Phase 1 emulator", "1", device.executeShellCommand("getprop ro.kernel.qemu").trim())
        val name = device.executeShellCommand("getprop ro.boot.qemu.avd_name").trim()
        assertEquals("Use the separate Phase 1 AVD", "video_converter_phase1", name)
        context.startActivity(context.packageManager.getLaunchIntentForPackage(context.packageName)!!
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK))
        assertTrue(device.wait(Until.hasObject(By.pkg(context.packageName)), 30_000))
    }
    private fun find(label: String): UiObject2? = device.findObject(By.desc(label).enabled(true))
        ?: device.findObject(By.text(label).enabled(true))
        ?: device.findObject(By.descStartsWith(label).enabled(true))
    private fun action(label: String): UiObject2 {
        device.findObject(By.scrollable(true))?.scroll(Direction.UP, 1f)
        repeat(10) {
            val node = device.wait(Until.findObject(By.descStartsWith(label).enabled(true).clickable(true)), 1_500)
                ?: device.findObject(By.text(label).enabled(true).clickable(true))
            if (node != null) return node
            device.findObject(By.scrollable(true))?.scroll(Direction.DOWN, .55f)
            device.waitForIdle(500)
        }
        throw AssertionError("Missing product action: $label")
    }
    private fun status(label: String) {
        repeat(10) {
            if (device.wait(Until.hasObject(By.descStartsWith(label)), 2_000) || device.hasObject(By.textStartsWith(label))) return
            device.findObject(By.scrollable(true))?.scroll(Direction.DOWN, .4f)
        }
        throw AssertionError("Missing product status: $label")
    }
    private val taskLabels = mapOf("compress" to "Make smaller", "video" to "Convert to MP4", "audio" to "Extract audio")
    private fun labelOf(node: UiObject2): String = node.contentDescription ?: node.text ?: ""
    /**
     * Opens the Files picker for [task]. First run shows identified task rows (NativeUiIds.homeTask); once any job
     * is saved the Library has only Add media, and the action chooser takes the task after the pick. Returns true
     * when the task is still to be chosen after the pick.
     */
    private fun beginTask(task: String, files: String): Boolean {
        val row = device.wait(Until.findObject(By.res("clipsail.home.task.id-$task").enabled(true).clickable(true)), 3_000)
        if (row != null) {
            assertTrue("Home task row differs: $task", labelOf(row).startsWith(taskLabels.getValue(task)))
            row.click(); status("Choose your file.")
            val title = device.wait(Until.findObject(By.res("clipsail.route.source")), 10_000)
            assertEquals(taskLabels[task], title?.let { labelOf(it) })
            action(files).click()
            return false
        }
        action("Add media").click(); action("Files").click()
        return true
    }
    /**
     * Waits for the Setup route id. Continue is tapped once, only beside the verified file card (a canceled or
     * earlier selection); the task row once, only on the action chooser. Never taps Start.
     */
    private fun reachSetup(task: String, chooser: Boolean) {
        val setup = if (task == "audio") "clipsail.route.audio-configure" else "clipsail.route.configure"
        var chose = false; var continued = false
        repeat(400) {
            if (device.hasObject(By.res(setup))) return
            val source = device.findObject(By.res("clipsail.route.source"))
            if (chooser && !chose && source != null && labelOf(source) == "Choose an action") {
                chose = true; action(taskLabels.getValue(task)).click()
            } else if (!continued && device.hasObject(By.descStartsWith("Imported copy verified."))
                && device.hasObject(By.desc("Continue").clickable(true).enabled(true))) {
                continued = true; action("Continue").click()
            }
            Thread.sleep(300)
        }
        throw AssertionError("Setup did not open for $task")
    }
    /** The current input's NativeUiIds.input(attempt, action) control. The encoded attempt owner never holds a dot. */
    private fun inputControl(action: String): UiObject2 {
        val selector = By.res(java.util.regex.Pattern.compile("clipsail\\.input\\.id-[^.]+\\.${java.util.regex.Pattern.quote(action)}"))
            .enabled(true).clickable(true)
        repeat(12) {
            val nodes = device.findObjects(selector)
            assertTrue("Ambiguous input control: $action", nodes.size < 2)
            if (nodes.size == 1) return nodes.single()
            device.findObject(By.scrollable(true))?.scroll(Direction.DOWN, .5f)
            device.waitForIdle(300)
        }
        throw AssertionError("Missing input control: $action")
    }
    /** Setup Start by its input id, which must carry the task's own label; exactly one tap. */
    private fun startSetup(task: String) {
        val start = inputControl("start")
        assertEquals(taskLabels[task], labelOf(start))
        start.click()
    }
    private fun root(label: String) {
        val drawer = By.desc("Show roots")
        val navigation = By.desc("Show navigation drawer")
        assertTrue("File picker drawer not ready", device.wait(Until.hasObject(drawer), 15_000)
            || device.hasObject(navigation))
        click(if (device.hasObject(drawer)) drawer else navigation)
        click(By.res("android:id/title").text(label)
            .hasAncestor(By.res("com.google.android.documentsui:id/roots_list")))
    }
    private fun pickMedia(name: String) {
        if (!device.wait(Until.hasObject(By.text(name)), 5_000)) {
            UiScrollable(UiSelector().scrollable(true)).scrollIntoView(UiSelector().text(name))
        }
        click(By.text(name))
    }
    private fun click(selector: BySelector) {
        repeat(5) {
            device.waitForIdle(1_000)
            val node = device.wait(Until.findObject(selector), 5_000)
            if (node != null) try { node.click(); return } catch (_: StaleObjectException) {}
        }
        throw AssertionError("System picker item unavailable: $selector")
    }
    private fun jobs() = File(context.filesDir, "jobs").listFiles().orEmpty().filter { it.extension == "json" }
        .associate { it.nameWithoutExtension to JSONObject(it.readText()) }
    private fun digest(input: InputStream): Pair<Long, String> {
        val sha = MessageDigest.getInstance("SHA-256")
        var bytes = 0L
        input.use { source ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val count = source.read(buffer); if (count < 0) break
                sha.update(buffer, 0, count); bytes += count
            }
        }
        return bytes to sha.digest().joinToString("") { "%02x".format(it) }
    }
    private fun nameCopy(name: String) {
        action("Save a copy").click()
        val field = device.wait(Until.findObject(By.clazz("android.widget.EditText")), 10_000)
        assertNotNull("Missing output name field", field)
        field!!.click()
        field.text = name
        assertTrue("Filename preview did not reflect the entered name", device.wait(Until.hasObject(By.desc("Will save as: $name")), 5_000)
            || device.hasObject(By.text("Will save as: $name")))
        action("Choose destination").click()
        assertTrue(device.wait(Until.hasObject(By.pkg("com.google.android.documentsui")), 15_000))
    }
    @Test fun namedSaveCancelAndSharePreserveCommittedResult() {
        val runId = InstrumentationRegistry.getArguments().getString("phase1Run")
            ?: java.util.UUID.randomUUID().toString().replace("-", "")
        require(runId.matches(Regex("[a-f0-9]{32}")))
        val before = jobs().keys
        val chooser = beginTask("video", "Files")
        root("Converter test media")
        val source = device.wait(Until.findObject(By.text("01 Local video.mp4")), 10_000)
        assertNotNull(source); click(By.text("01 Local video.mp4"))
        reachSetup("video", chooser)
        status("01 Local video.mp4")
        startSetup("video")
        status("Conversion complete")
        action("View result").click()
        status("Open video")
        val created = (jobs().keys - before).single()
        var job = jobs().getValue(created)
        assertEquals("completed", job.getString("state"))
        assertEquals(1, job.getInt("runCount"))
        val resultFile = File(context.filesDir, job.getString("resultPath"))
        val resultHash = digest(resultFile.inputStream())
        assertTrue(resultHash.first > 0)
        val expectedInput = digest(context.assets.open("flutter_assets/assets/fixtures/landscape.mp4"))
        assertEquals(expectedInput.second, job.getString("sourceSha256"))
        assertEquals(expectedInput, digest(File(context.filesDir, job.getString("inputPath")).inputStream()))
        val name = "Phase1-File-${System.currentTimeMillis()}.mp4"
        nameCopy(name)
        root("Downloads")
        val save = device.wait(Until.findObject(By.text("SAVE").enabled(true)), 10_000)
            ?: device.findObject(By.text("Save").enabled(true))
        assertNotNull("Missing system Save", save); save!!.click()
        status("Saved copy verified.")
        job = jobs().getValue(created)
        assertEquals("saved", job.getString("exportState")); assertTrue(job.getBoolean("exportVerified"))
        val savedAttempt = job.getString("exportAttemptId")
        val journal = File(context.filesDir, "export-journal/$savedAttempt.json")
        val entry = JSONObject(journal.readText())
        assertEquals(name, entry.getString("name"))
        val uri = Uri.parse(entry.getString("destination"))
        assertEquals("content", uri.scheme)
        assertEquals(resultHash, digest(context.contentResolver.openInputStream(uri)!!))
        device.takeScreenshot(File(evidence, "saved-result.png"))
        nameCopy("Phase1-Canceled-${System.currentTimeMillis()}.mp4")
        device.pressBack()
        status("File action canceled.")
        job = jobs().getValue(created)
        assertEquals("completed", job.getString("state"))
        assertEquals("canceled", job.getString("exportState"))
        assertEquals(resultHash, digest(resultFile.inputStream()))
        action("Share").click()
        assertTrue("System share sheet missing", device.wait(Until.hasObject(By.res("android:id/chooser_header")), 10_000)
            || device.hasObject(By.text("Nearby Share")) || device.hasObject(By.text("Quick Share"))
            || device.hasObject(By.textContains("Sharing")))
        device.takeScreenshot(File(evidence, "system-share.png"))
        device.pressBack()
        status("Share sheet closed.")
        job = jobs().getValue(created)
        assertEquals("handedOff", job.getString("exportState"))
        assertEquals("completed", job.getString("state")); assertEquals(1, job.getInt("runCount"))
        assertEquals(resultHash, digest(resultFile.inputStream()))
        assertEquals(resultHash, digest(context.contentResolver.openInputStream(uri)!!))
        assertEquals("Prior native save journal must stay unchanged", entry.toString(), JSONObject(journal.readText()).toString())
        File(evidence, "summary.json").writeText(JSONObject().put("schemaVersion", 1).put("runId", runId)
            .put("journey", "native Files import, MP4 conversion, named verified save, picker cancel, share dismissal")
            .put("resultPath", job.getString("resultPath"))
            .put("resultBytes", resultHash.first).put("resultSha256", resultHash.second)
            .put("inputSha256", expectedInput.second).put("runCount", job.getInt("runCount"))
            .put("savedAttemptBound", true).put("savedNameMatched", true).put("originalUnchanged", true)
            .put("savedCopyUnchangedAfterShare", true).put("shareRecipientSelected", false).toString(2))
    }
    private class SilentMessenger : BinaryMessenger {
        override fun send(channel: String, message: ByteBuffer?) {}
        override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) {}
        override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) {}
    }
    private fun checkPendingIsReadOnly(resultFile: File, hash: Pair<Long, String>, relative: String) {
        val attempt = "phase1-pending-${System.nanoTime()}"
        val values = ContentValues().apply {
            put(MediaStore.Video.Media.DISPLAY_NAME, "$attempt.mp4")
            put(MediaStore.Video.Media.MIME_TYPE, "video/mp4")
            put(MediaStore.Video.Media.RELATIVE_PATH, "Movies/ClipSail")
            put(MediaStore.Video.Media.IS_PENDING, 1)
        }
        val uri = context.contentResolver.insert(MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY), values)!!
        context.contentResolver.openOutputStream(uri)!!.use { output -> resultFile.inputStream().use { it.copyTo(output) } }
        val journal = ExportJournal(File(context.filesDir, "export-journal"))
        journal.prepare(attempt, relative, "$attempt.mp4", hash.first, hash.second, target = "library")
        journal.update(attempt, "selected", uri.toString())
        val before = journal.read(attempt)!!.toString()
        lateinit var bridge: MediaPlatform
        val done = CountDownLatch(1)
        var response: Map<*, *>? = null
        var failure: String? = null
        instrumentation.runOnMainSync {
            val activity = ActivityLifecycleMonitorRegistry.getInstance().getActivitiesInStage(Stage.RESUMED)
                .filterIsInstance<MainActivity>().single()
            bridge = MediaPlatform(activity, SilentMessenger())
            bridge.onMethodCall(MethodCall("checkSave", mapOf("path" to resultFile.path, "attempt" to attempt,
                "bytes" to hash.first, "sha256" to hash.second)), object : MethodChannel.Result {
                override fun success(result: Any?) { response = result as? Map<*, *>; done.countDown() }
                override fun error(code: String, message: String?, details: Any?) { failure = code; done.countDown() }
                override fun notImplemented() { failure = "notImplemented"; done.countDown() }
            })
        }
        assertTrue("Native reconciliation callback did not drain", done.await(15, TimeUnit.SECONDS))
        assertNull(failure); assertEquals("incomplete", response?.get("status"))
        context.contentResolver.query(uri, arrayOf(MediaStore.Video.Media.IS_PENDING), null, null, null)!!.use {
            assertTrue(it.moveToFirst()); assertEquals("A recovery read must never publish a pending row", 1, it.getInt(0))
        }
        assertEquals(hash, digest(context.contentResolver.openInputStream(uri)!!))
        assertEquals(before, journal.read(attempt)!!.toString())
        instrumentation.runOnMainSync { bridge.close() }
        // Deliberately retained: reconciliation never authorizes external cleanup.
    }
    @Test fun gallerySavePublishesVerifiedVideo() {
        val runId = InstrumentationRegistry.getArguments().getString("phase1Run")
            ?: java.util.UUID.randomUUID().toString().replace("-", "")
        require(runId.matches(Regex("[a-f0-9]{32}")))
        val before = jobs().keys
        val chooser = beginTask("video", "Files")
        root("Converter test media")
        val source = device.wait(Until.findObject(By.text("01 Local video.mp4")), 10_000)
        assertNotNull(source); click(By.text("01 Local video.mp4"))
        reachSetup("video", chooser)
        status("01 Local video.mp4")
        startSetup("video")
        status("Conversion complete")
        action("View result").click()
        status("Open video")
        val created = (jobs().keys - before).single()
        var job = jobs().getValue(created)
        assertEquals("completed", job.getString("state"))
        assertEquals(1, job.getInt("runCount"))
        val resultFile = File(context.filesDir, job.getString("resultPath"))
        val resultHash = digest(resultFile.inputStream())
        assertTrue(resultHash.first > 0)
        val expectedInput = digest(context.assets.open("flutter_assets/assets/fixtures/landscape.mp4"))
        assertEquals(expectedInput.second, job.getString("sourceSha256"))
        assertEquals(expectedInput, digest(File(context.filesDir, job.getString("inputPath")).inputStream()))
        val name = "Phase1-Gallery-${System.currentTimeMillis()}.mp4"
        action("Save a copy").click()
        action("Save to\nFiles").click()
        action("Gallery").click()
        val field = device.wait(Until.findObject(By.clazz("android.widget.EditText")), 10_000)!!
        field.click(); field.text = name
        status("Will save as: $name")
        action("Save to Gallery").click()
        status("Saved to Gallery.")
        job = jobs().getValue(created)
        assertEquals("saved", job.getString("exportState"))
        assertEquals("library", job.getString("exportTarget"))
        assertTrue(job.getBoolean("exportVerified"))
        assertFalse(job.getBoolean("exportSystemConfirmed"))
        val attempt = job.getString("exportAttemptId")
        val journal = File(context.filesDir, "export-journal/$attempt.json")
        val entry = JSONObject(journal.readText())
        assertEquals("library", entry.getString("target"))
        assertEquals("verified", entry.getString("phase"))
        assertEquals(name, entry.getString("name"))
        val uri = Uri.parse(entry.getString("destination"))
        val columns = arrayOf(android.provider.MediaStore.Video.Media.IS_PENDING,
            android.provider.MediaStore.Video.Media.DISPLAY_NAME, android.provider.MediaStore.Video.Media.RELATIVE_PATH)
        context.contentResolver.query(uri, columns, null, null, null)!!.use {
            assertTrue(it.moveToFirst())
            assertEquals(0, it.getInt(0)); assertEquals(name, it.getString(1))
            assertEquals("Movies/ClipSail/", it.getString(2))
        }
        assertEquals(resultHash, digest(context.contentResolver.openInputStream(uri)!!))
        action("Check save status").click()
        status("Saved to Gallery.")
        // Wait for the explicit read to complete before observing metadata.
        action("Save a copy") // Enabled only after the check callback drains.
        assertEquals("saved", jobs().getValue(created).getString("exportState"))
        assertEquals(entry.toString(), JSONObject(journal.readText()).toString())
        assertEquals(resultHash, digest(context.contentResolver.openInputStream(uri)!!))
        assertEquals(resultHash, digest(resultFile.inputStream()))
        assertEquals(expectedInput, digest(File(context.filesDir, job.getString("inputPath")).inputStream()))
        assertEquals(1, jobs().getValue(created).getInt("runCount"))
        checkPendingIsReadOnly(resultFile, resultHash, job.getString("resultPath"))
        device.takeScreenshot(File(evidence, "gallery-result.png"))
        File(evidence, "gallery-summary.json").writeText(JSONObject().put("schemaVersion", 1).put("runId", runId)
            .put("resultPath", job.getString("resultPath")).put("resultBytes", resultHash.first)
            .put("resultSha256", resultHash.second).put("inputSha256", expectedInput.second)
            .put("attempt", attempt).put("published", true).put("readbackMatched", true)
            .put("readOnlyCheckRetainedJournal", true).put("pendingRecoveryReadOnly", true).put("runCount", 1).toString(2))
    }
    @Test fun optionalNotificationSettingsAndDenial() {
        assertTrue(android.os.Build.VERSION.SDK_INT >= 33)
        assertEquals(android.content.pm.PackageManager.PERMISSION_DENIED,
            context.checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS))
        val allow = By.res(java.util.regex.Pattern.compile("(?:com[.]android|com[.]google[.]android)[.]permissioncontroller:id/permission_allow_button"))
        val deny = By.res(java.util.regex.Pattern.compile("(?:com[.]android|com[.]google[.]android)[.]permissioncontroller:id/permission_deny_button"))
        assertFalse("Startup must only query permission", device.hasObject(allow))
        action("Settings").click()
        status("Processing notifications are off.")
        assertFalse("Settings entry must only query permission", device.hasObject(allow))
        action("Allow notifications").click()
        assertTrue(device.wait(Until.hasObject(deny), 10_000))
        device.findObject(deny).click()
        status("Processing notifications are off.")
        instrumentation.runOnMainSync { assertFalse(ProcessingNotifications.hasPending) }
        action("Notification settings").click()
        assertTrue(device.wait(Until.hasObject(By.pkg("com.android.settings")), 10_000))
        device.pressBack()
        status("Processing notifications are off.")
        assertFalse("Resume must not prompt again", device.hasObject(allow))
        assertEquals(android.content.pm.PackageManager.PERMISSION_DENIED,
            context.checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS))
        action("Home").click()
        status("A little smaller.")
        device.takeScreenshot(File(evidence, "notification-denied-home.png"))
    }
    @Test fun compressionPresetsProduceVerifiedResults() {
        val runId = InstrumentationRegistry.getArguments().getString("phase1Run")
            ?: java.util.UUID.randomUUID().toString().replace("-", "")
        require(runId.matches(Regex("[a-f0-9]{32}")))
        val expectedInput = digest(context.assets.open("flutter_assets/assets/fixtures/landscape.mp4"))
        val cases = org.json.JSONArray()
        for ((preset, label) in listOf("smaller" to "Smaller", "balanced" to "Balanced", "higherQuality" to "Higher quality")) {
            val before = jobs().keys
            val chooser = beginTask("compress", "Files"); root("Converter test media")
            click(By.text("01 Local video.mp4"))
            reachSetup("compress", chooser)
            // Quality rows and Start are identified controls; Start must be enabled with its own task label.
            inputControl("quality-$preset").click()
            startSetup("compress")
            status("Conversion complete")
            action("View result").click(); status("Open video")
            val created = (jobs().keys - before).single()
            val job = jobs().getValue(created)
            assertEquals("completed", job.getString("state"))
            assertEquals(1, job.getInt("runCount")); assertEquals(preset, job.getString("compressionPreset"))
            assertEquals(expectedInput.second, job.getString("sourceSha256"))
            assertEquals(expectedInput, digest(File(context.filesDir, job.getString("inputPath")).inputStream()))
            val actual = digest(File(context.filesDir, job.getString("resultPath")).inputStream())
            assertEquals(actual.second, job.getString("resultSha256")); assertEquals(actual.first, job.getLong("resultBytes"))
            cases.put(JSONObject().put("preset", preset).put("jobId", created)
                .put("resultPath", job.getString("resultPath")).put("resultBytes", actual.first)
                .put("resultSha256", actual.second).put("request", job.getJSONObject("request")))
            device.takeScreenshot(File(evidence, "compression-$preset.png"))
            action("Convert another file").click()
        }
        File(evidence, "compression-summary.json").writeText(JSONObject().put("schemaVersion", 1)
            .put("runId", runId).put("inputSha256", expectedInput.second).put("cases", cases).toString(2))
    }
    private fun startCompression() {
        startSetup("compress")
    }
    @org.junit.Ignore("Custom target sizes are deferred from launch; retain historical UI recipe and separate engine qualification")
    @Test fun targetSizeMetAndExplicitLargerAlternative() {
        val runId = InstrumentationRegistry.getArguments().getString("phase1Run")
            ?: java.util.UUID.randomUUID().toString().replace("-", "")
        val original = digest(context.assets.open("flutter_assets/assets/fixtures/landscape.mp4"))
        val cases = org.json.JSONArray()
        for ((text, cap) in listOf(".12" to 120000, ".1" to 100000)) {
            val before = jobs().keys
            action("Compress video").click(); action("Files").click(); root("Converter test media")
            click(By.text("01 Local video.mp4")); status("Imported copy verified.")
            action("Continue").click(); status("Make room for more."); action("Target size").click()
            val field = device.wait(Until.findObject(By.clazz("android.widget.EditText")), 10_000)!!
            field.click(); field.text = text
            status("Maximum size: 0" + text + " MB")
            device.takeScreenshot(File(evidence, "target-plan-$cap.png"))
            startCompression()
            if (cap == 120000) status("Conversion complete") else status("Size limit not met")
            val id = (jobs().keys - before).single()
            var job = jobs().getValue(id)
            assertEquals(1, job.getInt("runCount")); assertTrue(job.getInt("encodeAttempts") in 1..2)
            assertEquals(cap, job.getJSONObject("request").getJSONObject("videoSettings").getInt("targetBytes"))
            assertEquals(original.second, job.getString("sourceSha256"))
            assertEquals(original, digest(File(context.filesDir, job.getString("inputPath")).inputStream()))
            val relative = if (cap == 120000) job.getString("resultPath") else job.getString("oversizedPath")
            val file = File(context.filesDir, relative)
            val actual = digest(file.inputStream())
            assertTrue(relative.contains("/run-1/"))
            if (cap == 120000) {
                assertEquals("completed", job.getString("state")); assertTrue(actual.first <= cap)
                action("View result").click(); status("Open video")
            } else {
                assertEquals("failed", job.getString("state")); assertEquals("targetUnreachable", job.getString("error"))
                assertTrue(actual.first > cap)
                assertTrue(File(file.parentFile, "oversized.json").isFile)
                assertFalse(File(file.parentFile, "artifact.json").exists())
                action("Use larger result").click(); status("Use the larger result?")
                action("Not now").click()
                assertEquals("none", jobs().getValue(id).getString("exportState"))
                action("Use larger result").click(); action("View larger alternative").click()
                status("Larger alternative")
                assertEquals(1, jobs().getValue(id).getInt("runCount"))
                val name = "Phase1-Target-Larger-${System.currentTimeMillis()}.mp4"
                nameCopy(name); root("Downloads")
                click(By.text("SAVE").enabled(true))
                status("Saved copy verified.")
                job = jobs().getValue(id)
                assertEquals("failed", job.getString("state")); assertTrue(job.getBoolean("exportVerified"))
                assertEquals("saved", job.getString("exportState"))
                val journal = JSONObject(File(context.filesDir, "export-journal/${job.getString("exportAttemptId")}.json").readText())
                assertEquals(relative, journal.getString("source")); assertEquals(name, journal.getString("name"))
                assertEquals(actual, digest(context.contentResolver.openInputStream(Uri.parse(journal.getString("destination")))!!))
            }
            cases.put(JSONObject().put("jobId", id).put("targetBytes", cap).put("path", relative)
                .put("bytes", actual.first).put("sha256", actual.second).put("explicitAlternative", cap == 100000))
            device.takeScreenshot(File(evidence, "target-result-$cap.png"))
            action("Convert another file").click()
        }
        File(evidence, "target-summary.json").writeText(JSONObject().put("runId", runId)
            .put("inputSha256", original.second).put("cases", cases).toString(2))
    }

    @Test fun audioExtractionAndConversion() {
        val runId = InstrumentationRegistry.getArguments().getString("phase1Run")!!
        require(runId.matches(Regex("[a-f0-9]{32}")))
        val cases = org.json.JSONArray()
        for ((sourceName, target) in listOf("01 Local video.mp4" to "mp3", "08 Local audio.wav" to "m4a")) {
            val before = jobs().keys
            val chooser = beginTask("audio", "Files · video or audio"); root("Converter test media")
            pickMedia(sourceName); reachSetup("audio", chooser)
            inputControl("format-$target").click()
            startSetup("audio"); status("Conversion complete")
            action("View result").click(); status("Listen to audio")
            val created = (jobs().keys - before).single()
            val job = jobs().getValue(created)
            assertEquals("completed", job.getString("state"))
            assertEquals(target, job.getJSONObject("request").getString("audioTarget"))
            assertEquals(1, job.getInt("runCount"))
            val result = digest(File(context.filesDir, job.getString("resultPath")).inputStream())
            val name = "Phase1-Audio-$runId.$target"
            nameCopy(name); root("Downloads")
            click(By.text("SAVE").enabled(true)); status("Saved copy verified.")
            val saved = jobs().getValue(created)
            val attempt = saved.getString("exportAttemptId")
            val entry = JSONObject(File(context.filesDir, "export-journal/$attempt.json").readText())
            assertEquals(name, entry.getString("name"))
            assertEquals(result, digest(context.contentResolver.openInputStream(Uri.parse(entry.getString("destination")))!!))
            action("Share").click()
            assertTrue("Missing system share sheet", device.wait(Until.hasObject(By.res("android:id/chooser_header")), 10_000)
                || device.hasObject(By.textContains("Sharing")) || device.hasObject(By.text("Quick Share")))
            device.pressBack(); status("Share sheet closed.")
            assertEquals("completed", jobs().getValue(created).getString("state"))
            cases.put(JSONObject().put("jobId", created).put("target", target).put("savedAttempt", attempt))
            device.takeScreenshot(File(evidence, "audio-$target.png"))
            action("Convert another file").click()
        }
        val beforeSilent = jobs().keys
        val silentChooser = beginTask("audio", "Files · video or audio")
        root("Converter test media"); pickMedia("09 Silent video.mp4")
        // Media first, the chooser disables Extract audio with its reason; task first, Setup opens and says so.
        status(if (silentChooser) "This file has no sound" else "This file has no audio track.")
        assertEquals(beforeSilent, jobs().keys)
        File(evidence, "audio-summary.json").writeText(JSONObject().put("runId", runId).put("cases", cases)
            .put("missingTrackBlocked", true).put("shareRecipientSelected", false).toString(2))
    }

    /**
     * Acts on the exact Library row [id]. "Manage entry" targets the row's
     * overflow menu button. "Open row" taps the row's own open target: the
     * redesigned row has no separate Open result/Review job button, and its
     * inline Restart/Review/Check tonal button is excluded from semantics
     * (it only opens the same job page).
     */
    private fun recentAction(id: String, label: String) {
        val rowSelector = By.res("recent-job-$id")
        repeat(30) {
            val row = device.wait(Until.findObject(rowSelector), 1_000)
            val action = if (label == "Open row")
                row?.findObjects(By.clickable(true).enabled(true))
                    ?.firstOrNull { it.contentDescription?.startsWith("Manage entry") != true }
            else
                row?.findObject(By.descStartsWith(label).enabled(true).clickable(true))
                    ?: row?.findObject(By.text(label).enabled(true).clickable(true))
            if (action != null) { action.click(); return }
            device.findObject(By.scrollable(true))?.scroll(Direction.DOWN, .35f)
            device.waitForIdle(300)
        }
        throw AssertionError("Missing action $label on the exact current Library job $id")
    }
    private fun removedEntries() {
        action("More options").click(); action("Removed entries (").click(); status("Removed entries")
    }
    @Test fun retentionExpiryShowsReselectGuidance() {
        val id = InstrumentationRegistry.getArguments().getString("phase1ExpiredJob")!!
        val runId = InstrumentationRegistry.getArguments().getString("phase1Run")!!
        assertTrue(id.matches(Regex("retention-expired-[0-9]+")))
        action("Settings").click(); action("App storage").click()
        status("Storage checked."); status("Managed storage:")
        device.takeScreenshot(File(evidence, "retention-storage.png"))
        device.pressBack(); action("Library").click(); removedEntries()
        recentAction(id, "Open row")
        status("The staged input has expired")
        assertFalse(device.hasObject(By.descStartsWith("Restart conversion")))
        assertFalse(device.hasObject(By.text("Restart conversion")))
        device.takeScreenshot(File(evidence, "retention-expired.png"))
        File(evidence, "retention-summary.json").writeText(JSONObject()
            .put("runId",runId).put("jobId",id).put("reselectGuidance",true).toString())
    }

    @Test fun recentManagementKeepsSourcesAndExternalCopy() {
        val runId = InstrumentationRegistry.getArguments().getString("phase1Run")!!
        require(runId.matches(Regex("[a-f0-9]{32}")))
        val before = jobs().keys
        val chooser = beginTask("audio", "Files · video or audio")
        root("Converter test media"); pickMedia("01 Local video.mp4")
        reachSetup("audio", chooser)
        inputControl("format-mp3").click(); startSetup("audio")
        status("Conversion complete"); action("View result").click(); status("Listen to audio")
        val id = (jobs().keys - before).single()
        var job = jobs().getValue(id)
        val resultFile = File(context.filesDir, job.getString("resultPath"))
        val result = digest(resultFile.inputStream())
        val inputFile = File(context.filesDir, job.getString("inputPath"))
        val input = digest(inputFile.inputStream())
        val name = "Phase1-Recent-$runId.mp3"
        nameCopy(name); root("Downloads"); click(By.text("SAVE").enabled(true))
        status("Saved copy verified.")
        job = jobs().getValue(id)
        val attempt = job.getString("exportAttemptId")
        val journalFile = File(context.filesDir, "export-journal/$attempt.json")
        val journal = journalFile.readBytes()
        val entry = JSONObject(String(journal))
        val saved = Uri.parse(entry.getString("destination"))
        assertEquals(result, digest(context.contentResolver.openInputStream(saved)!!))
        action("Convert another file").click(); action("Library").click(); status("Library")
        recentAction(id, "Open row"); status("Listen to audio")
        device.pressBack(); status("Library")
        // Removal no longer asks for confirmation: it hides the entry and
        // offers Undo. The old Keep entry cancel path is replaced by Undo,
        // which must leave the entry visible and unchanged.
        fun entry() = JSONObject(jobs().getValue(id).toString()).apply { remove("updatedAt"); remove("revision") }.toString()
        val beforeRemove = entry()
        recentAction(id, "Manage entry"); action("Remove from Library").click()
        status("Removed from Library")
        assertTrue(jobs().getValue(id).getBoolean("historyRemoved"))
        // Undo restores silently (no second snackbar), so wait on the record.
        action("Undo").click()
        var waits = 0
        while (jobs().getValue(id).optBoolean("historyRemoved") && waits++ < 50) Thread.sleep(100)
        assertFalse(jobs().getValue(id).optBoolean("historyRemoved"))
        assertEquals(beforeRemove, entry())
        assertEquals(result, digest(resultFile.inputStream())); assertEquals(input, digest(inputFile.inputStream()))
        recentAction(id, "Open row"); status("Listen to audio")
        device.pressBack(); status("Library")
        recentAction(id, "Manage entry"); action("Remove from Library").click()
        status("Removed from Library")
        assertTrue(jobs().getValue(id).getBoolean("historyRemoved")); assertEquals(result, digest(resultFile.inputStream()))
        removedEntries()
        recentAction(id, "Open row"); status("Listen to audio")
        device.pressBack(); status("Removed entries")
        recentAction(id, "Manage entry"); action("Restore to Library").click()
        status("Restored to Library"); assertFalse(jobs().getValue(id).optBoolean("historyRemoved"))
        action("Back to Library").click()
        recentAction(id, "Manage entry"); action("Delete app-owned result").click()
        action("Keep result").click(); assertEquals(result, digest(resultFile.inputStream()))
        recentAction(id, "Manage entry"); action("Delete app-owned result").click(); action("Delete app result").click()
        status("App-owned result deleted.")
        job = jobs().getValue(id)
        assertEquals("deleted", job.getString("state")); assertFalse(job.optBoolean("resultDeletionPending"))
        assertFalse(resultFile.exists()); assertTrue(job.isNull("resultPath")); assertEquals(1, job.getInt("runCount"))
        assertEquals(input, digest(inputFile.inputStream()))
        assertArrayEquals(journal, journalFile.readBytes())
        assertEquals(result, digest(context.contentResolver.openInputStream(saved)!!))
        device.takeScreenshot(File(evidence, "recent-deleted.png"))
        File(evidence, "recent-summary.json").writeText(JSONObject().put("runId", runId).put("jobId", id)
            .put("savedAttempt", attempt).put("resultBytes", result.first).put("resultSha256", result.second)
            .put("inputSha256", input.second).put("resultPath", resultFile.relativeTo(context.filesDir).path)
            .put("removeCancelPreserved", true).put("deleteCancelPreserved", true).put("restoredEntry", true).toString(2))
    }

    @Test fun recentDeletionSurvivesRelaunch() {
        val runId = InstrumentationRegistry.getArguments().getString("phase1Run")!!
        val summary = JSONObject(File(evidence, "recent-summary.json").readText())
        assertEquals(runId, summary.getString("runId"))
        val id = summary.getString("jobId")
        action("Library").click(); status("Library")
        recentAction(id, "Manage entry")
        assertFalse(device.hasObject(By.desc("Delete app-owned result")))
        device.pressBack()
        val job = jobs().getValue(id)
        assertEquals("deleted", job.getString("state")); assertEquals(1, job.getInt("runCount"))
        assertFalse(File(context.filesDir, summary.getString("resultPath")).exists())
        val entry = JSONObject(File(context.filesDir, "export-journal/${summary.getString("savedAttempt")}.json").readText())
        val actual = digest(context.contentResolver.openInputStream(Uri.parse(entry.getString("destination")))!!)
        assertEquals(summary.getLong("resultBytes"), actual.first)
        assertEquals(summary.getString("resultSha256"), actual.second)
        device.takeScreenshot(File(evidence, "recent-deleted-relaunch.png"))
    }

}
