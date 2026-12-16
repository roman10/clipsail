package com.example.video_converter

import android.content.Intent
import android.content.pm.ApplicationInfo
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.*
import org.json.JSONObject
import org.junit.*
import org.junit.Assert.*
import org.junit.runner.RunWith
import java.io.File
import java.security.MessageDigest
import java.util.regex.Pattern

/** Normal-main product checks, never a harness entry point. Host owns exact
 * app/data backup + restore. This suite never installs, clears, deletes, saves
 * externally, purchases, touches personal media or retries a failed journey. */
@RunWith(AndroidJUnit4::class)
class Phase2ShellUiTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context get() = instrumentation.targetContext
    private val device = UiDevice.getInstance(instrumentation)
    private lateinit var evidence: File
    private var prior = emptyMap<String, String>()
    private var priorJobs = emptySet<String>()
    private var allowedChanges = emptySet<String>()
    private val protected = listOf("jobs", "inputs", "results", "export-journal", "diagnostics", "profiles", "result-names", "queue")
    private fun hash(bytes: ByteArray) = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
    private fun manifest(): Map<String, String> = protected.flatMap { root ->
        File(context.filesDir, root).walkTopDown().onEnter { check(!java.nio.file.Files.isSymbolicLink(it.toPath())); true }
            .filter { it.exists() }.mapNotNull { file ->
                check(!java.nio.file.Files.isSymbolicLink(file.toPath()))
                if (file.isFile) file.relativeTo(context.filesDir).path to hash(file.readBytes()) else null
            }.toList()
    }.toMap()
    private fun jobs(): Map<String, JSONObject> = File(context.filesDir, "jobs").listFiles().orEmpty()
        .filter { it.extension == "json" }.associate { it.nameWithoutExtension to JSONObject(it.readText()) }
    private fun owned(relative: String): File {
        require(!relative.startsWith("/") && relative.split('/').none { it == ".." })
        return File(context.filesDir, relative).also { require(it.canonicalPath.startsWith(context.filesDir.canonicalPath + "/")) }
    }
    private fun capture(name: String) {
        device.dumpWindowHierarchy(File(evidence, "$name.xml")); device.takeScreenshot(File(evidence, "$name.png"))
    }
    @Before fun launch() {
        val args = InstrumentationRegistry.getArguments()
        assertEquals("Explicit host preservation preflight required", "true", args.getString("phase2ShellPermit"))
        val expected = args.getString("phase2ShellAvd") ?: error("Owned AVD name required")
        require(expected.startsWith("video_converter_"))
        assertEquals("1", device.executeShellCommand("getprop ro.kernel.qemu").trim())
        assertEquals(expected, device.executeShellCommand("getprop ro.boot.qemu.avd_name").trim())
        assertTrue(context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0)
        assertTrue(context.packageName in setOf("com.example.video_converter", "app.clipsail.review"))
        assertTrue("Never replace live work", jobs().values.none { it.getString("state") in setOf("inspecting", "processing", "validating") })
        val run = args.getString("phase2ShellRun") ?: error("Unique evidence run required")
        require(run.matches(Regex("[a-f0-9]{32}")))
        evidence = File(context.getExternalFilesDir(null), "phase2-shell/$run").apply { mkdirs() }
        context.startActivity(context.packageManager.getLaunchIntentForPackage(context.packageName)!!
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK))
        assertTrue(device.wait(Until.hasObject(By.pkg(context.packageName)), 30_000))
        status("Library")
        await("Startup must become idle") { !has("Loading saved jobs") }
        prior = manifest(); priorJobs = jobs().keys
        File(evidence, "before.json").writeText(JSONObject(prior).toString(2))
        capture("cold-library")
    }
    @After fun preserve() {
        if (!::evidence.isInitialized) return
        capture("final")
        val after = manifest(); File(evidence, "after.json").writeText(JSONObject(after).toString(2))
        for ((path, digest) in prior) if (path !in allowedChanges) assertEquals("Previously retained file changed: $path", digest, after[path])
        val fixture = File(context.cacheDir, "input-provider-fixture.mp4")
        if (fixture.exists()) assertEquals(hash(context.assets.open("flutter_assets/assets/fixtures/landscape.mp4").use { it.readBytes() }), hash(fixture.readBytes()))
    }
    private fun action(label: String): UiObject2 {
        check(device.currentPackageName == context.packageName) { "Unrelated foreground application" }
        repeat(16) {
            val node = device.findObject(By.pkg(context.packageName).descStartsWith(label).enabled(true).clickable(true))
                ?: device.findObject(By.pkg(context.packageName).text(label).enabled(true).clickable(true))
            if (node != null && node.visibleBounds.height() >= 40) return node
            device.findObject(By.scrollable(true))?.scroll(Direction.DOWN, .45f)
            device.waitForIdle(300)
        }
        throw AssertionError("Missing enabled own-app action: $label")
    }
    /** Current input's NativeUiIds.input(attempt, action) control, any role. The
     * encoded attempt has no dot and By.res matches the whole id, so
     * edit-trim-start never matches edit-trim-start-handle. */
    private fun inputAction(action: String): UiObject2 {
        val selector = By.pkg(context.packageName)
            .res(Pattern.compile("clipsail\\.input\\.id-[^.]+\\." + Pattern.quote(action))).enabled(true).clickable(true)
        repeat(16) {
            check(device.currentPackageName == context.packageName) { "Unrelated foreground application" }
            val nodes = device.findObjects(selector).filter { it.visibleBounds.height() >= 40 }
            check(nodes.size <= 1) { "Ambiguous input control: $action" }
            if (nodes.size == 1) return nodes.single()
            device.findObject(By.pkg(context.packageName).scrollable(true))?.scroll(Direction.DOWN, .45f)
            device.waitForIdle(300)
        }
        capture("missing-input-control"); throw AssertionError("Missing enabled input control: $action")
    }
    private fun route(id: String) = await("Missing route: $id", 30_000) {
        device.currentPackageName == context.packageName && device.hasObject(By.pkg(context.packageName).res(id))
    }
    private fun has(label: String) = device.hasObject(By.descStartsWith(label)) || device.hasObject(By.textStartsWith(label))
    private fun status(label: String, timeout: Long = 30_000) {
        val until = System.currentTimeMillis() + timeout
        while (System.currentTimeMillis() < until) { if (device.currentPackageName == context.packageName && has(label)) return; device.waitForIdle(300) }
        capture("missing-status"); throw AssertionError("Missing status: $label")
    }
    private fun await(label: String, timeout: Long = 90_000, condition: () -> Boolean) {
        val until = System.currentTimeMillis() + timeout
        while (System.currentTimeMillis() < until) { if (condition()) return; Thread.sleep(100) }
        capture("timed-out"); throw AssertionError(label)
    }
    private fun measured(label: String) {
        val until = System.currentTimeMillis() + 90_000
        while (System.currentTimeMillis() < until) {
            check(device.currentPackageName == context.packageName)
            val rows = device.findObjects(By.pkg(context.packageName).desc(label)) +
                device.findObjects(By.pkg(context.packageName).text(label))
            if (rows.any { it.visibleBounds.height() > 0 }) return
            device.findObject(By.pkg(context.packageName).scrollable(true))?.scroll(Direction.DOWN, .35f)
            device.waitForIdle(300)
        }
        capture("missing-measured-fact")
        throw AssertionError("Missing measured metadata: $label")
    }
    private fun inspectEditedResult() {
        action("Media details").click(); status("Media details"); status("Duration: 2.000 s")
        measured("Duration: 2.000 s")
        measured("Video 1 codec: h264")
        measured("Video 1 dimensions: 240 × 320 pixels (encoded)")
        measured("Video 1 frame rate: 30.0 fps")
        measured("Audio: None")
        capture("inspector-measured-output")
        // This fact is rendered only after the verified retained original has
        // finished probing; it cannot come from the two-second output.
        measured("Duration: 3.000 s")
        measured("Video 1 codec: h264")
        measured("Video 1 dimensions: 320 × 240 pixels (encoded)")
        measured("Video 1 frame rate: 30.0 fps")
        measured("Audio 1 codec: aac")
        measured("Audio 1 sample rate: 44100 Hz")
        measured("Audio 1 channels: 1 channels")
        capture("inspector-measured-original")
        device.pressBack(); status("Open video")
    }
    private fun openFiles() {
        if (has("Browse files")) action("Browse files").click()
        else { action("Add media").click(); action("Files").click() }
    }
    private fun provider() {
        val drawer = device.wait(Until.findObject(By.desc("Show roots")), 15_000)
            ?: device.findObject(By.desc("Show navigation drawer")) ?: error("Files drawer missing")
        drawer.click()
        val selector = By.res("android:id/title").text("Converter test media")
            .hasAncestor(By.res("com.google.android.documentsui:id/roots_list"))
        var priorBounds: android.graphics.Rect? = null
        var stableBounds: android.graphics.Rect? = null
        await("Unique synthetic provider root must settle", 10_000) {
            check(device.currentPackageName == "com.google.android.documentsui")
            val roots = device.findObjects(selector)
            check(roots.size <= 1) { "Ambiguous synthetic provider roots" }
            try {
                val bounds = roots.singleOrNull()?.visibleBounds
                val settled = bounds != null && bounds.width() > 0 && bounds.height() > 0 && bounds == priorBounds
                priorBounds = bounds?.let { android.graphics.Rect(it) }
                if (settled) stableBounds = android.graphics.Rect(bounds!!)
                settled
            } catch (_: StaleObjectException) {
                priorBounds = null
                false
            }
        }
        // Provider enumeration redraws the drawer. Reacquire until observed
        // bounds settle, then send one tap; never repeat a potentially sent tap.
        val bounds = checkNotNull(stableBounds)
        check(device.currentPackageName == "com.google.android.documentsui")
        assertTrue(device.click(bounds.centerX(), bounds.centerY()))
        assertTrue("Files drawer did not close", device.wait(Until.gone(By.res("com.google.android.documentsui:id/roots_list")), 10_000))
        assertTrue(device.wait(Until.hasObject(By.text("01 Local video.mp4")), 10_000))
    }
    private fun input(multiple: Boolean = false) {
        provider()
        val first = device.findObject(By.text("01 Local video.mp4")) ?: error("Owned local fixture absent")
        if (!multiple) first.click() else {
            first.longClick()
            (device.findObject(By.text("02 Unknown length.mp4")) ?: error("Second owned fixture absent")).click()
            val done = device.findObject(By.res("com.google.android.documentsui:id/action_menu_select"))
                ?: device.findObject(By.text("OPEN")) ?: device.findObject(By.text("Open")) ?: error("Files selection confirmation missing")
            done.click()
        }
        status("Imported copy verified.", 90_000)
    }
    private fun trim(edit: String, value: String) {
        inputAction("edit-$edit").click()
        // The strip's handle and time button also read "Trim start"/"Trim end".
        // The modal dialog hides them, so check its title after its field.
        val field = device.wait(Until.findObject(By.clazz("android.widget.EditText")), 30_000) ?: error("Trim field missing")
        status(if (edit == "trim-start") "Trim start" else "Trim end")
        field.text = value
        action("Apply").click()
    }
    private fun verify(job: JSONObject, edited: Boolean) {
        assertEquals("completed", job.getString("state")); assertEquals(1, job.getInt("runCount"))
        val source = owned(job.getString("inputPath")); val output = owned(job.getString("resultPath"))
        val receipt = JSONObject(File(output.parentFile, "artifact.json").readText())
        assertEquals(hash(source.readBytes()), job.getString("sourceSha256"))
        assertEquals(job.getString("sourceSha256"), receipt.getString("sourceSha256"))
        assertEquals(hash(output.readBytes()), job.getString("resultSha256")); assertEquals(job.getString("resultSha256"), receipt.getString("sha256"))
        assertEquals(output.length(), job.getLong("resultBytes"))
        if (edited) {
            val edits = job.getJSONObject("request").getJSONObject("videoSettings").getJSONObject("edits")
            assertEquals(500_000L, edits.getLong("trimStartUs")); assertEquals(2_500_000L, edits.getLong("trimEndUs"))
            assertEquals(1, edits.getInt("quarterTurns")); assertTrue(edits.getBoolean("mute"))
            val actual = job.getJSONObject("actual"); val streams = actual.getJSONArray("streams")
            val tracks = (0 until streams.length()).map { streams.getJSONObject(it) }
            assertTrue(tracks.none { it.getString("codec_type") == "audio" })
            val video = tracks.single { it.getString("codec_type") == "video" }
            assertTrue(video.getInt("height") > video.getInt("width"))
            assertTrue(kotlin.math.abs(actual.getJSONObject("format").getString("duration").toDouble() - 2.0) <= .25)
        }
        File(evidence, "job-${job.getString("id")}.json").writeText(job.toString(2))
    }
    @Test fun coldLaunchTabsDoNotAdmitJobs() {
        action("Queue").click(); capture("queue-tab"); action("Settings").click(); status("Simple by design")
        capture("settings-tab"); action("Library").click(); capture("library-return")
        assertEquals(priorJobs, jobs().keys)
    }
    @Test fun realInputEditedResultAndSelectedResultsNavigation() {
        openFiles(); input(); action("Convert to MP4").click(); route("clipsail.route.configure")
        trim("trim-start", "0.5"); trim("trim-end", "2.5"); action("Rotate").click(); action("No sound").click()
        capture("reviewed-edits"); assertEquals(priorJobs, jobs().keys)
        val start = inputAction("start")
        assertTrue("Start must name the reviewed task", (start.contentDescription ?: start.text).orEmpty().startsWith("Convert to MP4"))
        start.click()
        await("One completed edited result", 180_000) { val added = jobs().filterKeys { it !in priorJobs }; added.size == 1 && added.values.single().getString("state") == "completed" }
        val job = jobs().filterKeys { it !in priorJobs }.values.single(); verify(job, true)
        status("Conversion complete"); action("View result").click(); status("Open video"); capture("edited-result"); inspectEditedResult()
        action("Convert another file").click(); action("Select results").click(); status("Save or share completed results")
        capture("selected-results-free-route")
        assertEquals("No external action requested", "none", jobs().getValue(job.getString("id")).getString("exportState"))
    }
    @Test fun durableQueueAdmissionDoesNotStart() {
        assertFalse("Host must preserve existing queues; use a preflighted candidate workspace with no current queue", File(context.filesDir, "queue/queue.json").exists())
        openFiles()
        await("Explicitly opened Files picker must be visible before canceling", 30_000) {
            device.currentPackageName == "com.google.android.documentsui" &&
                (device.hasObject(By.pkg("com.google.android.documentsui").desc("Show roots")) ||
                    device.hasObject(By.pkg("com.google.android.documentsui").desc("Show navigation drawer")))
        }
        device.pressBack(); status("Choose your file.")
        action("Select several files · Pro").click(); input(true)
        action("Convert to MP4").click(); status("Review every file."); action("Add 2 to queue").click(); status("Start queue")
        val waiting = jobs().filterKeys { it !in priorJobs }.values
        assertEquals(2, waiting.size)
        assertTrue(waiting.all { it.getString("state") == "ready" && it.getInt("runCount") == 0 && it.getInt("encodeAttempts") == 0 && it.isNull("resultPath") })
        capture("durable-queue-before-explicit-start")
        // Host stops the app, snapshots and independently audits these ready
        // records before authorizing the separate cold-relaunch Start case.
    }
    @Test fun durableQueueExplicitStartAfterRelaunch() {
        assertEquals("Stopped ready checkpoint must be independently audited first", "true",
            InstrumentationRegistry.getArguments().getString("phase2ShellReadyQueueConfirmed"))
        val queue = JSONObject(File(context.filesDir, "queue/queue.json").readText())
        val members = queue.getJSONArray("members")
        assertEquals(2, members.length())
        val ids = (0 until members.length()).map { index ->
            val member = members.getJSONObject(index)
            assertEquals("waiting", member.getString("state"))
            member.getString("jobId")
        }.toSet()
        assertEquals(2, ids.size)
        val reviewed = jobs().filterKeys { it in ids }
        assertEquals(2, reviewed.size)
        assertTrue(reviewed.values.all { it.getString("state") == "ready" && it.getInt("runCount") == 0 && it.getInt("encodeAttempts") == 0 && it.isNull("resultPath") })
        action("Queue").click(); status("Start queue")
        capture("cold-relaunch-still-waits-for-start")
        // Only these admitted members and the current queue may transition.
        allowedChanges = ids.map { "jobs/$it.json" }.toSet() + "queue/queue.json"
        action("Start queue").click()
        await("Two independent completed queue results", 240_000) { jobs().filterKeys { it in ids }.values.all { it.getString("state") == "completed" } }
        assertEquals("No new jobs on Continue", priorJobs, jobs().keys)
        jobs().filterKeys { it in ids }.forEach { (id, completed) ->
            for (field in listOf("request", "inputPath", "sourceSha256", "sourceBytes", "snapshots", "compressionPreset")) {
                assertEquals("Admitted member changed: $field", reviewed.getValue(id).opt(field)?.toString(), completed.opt(field)?.toString())
            }
            verify(completed, false)
        }
        capture("durable-queue-completed")
    }
}
