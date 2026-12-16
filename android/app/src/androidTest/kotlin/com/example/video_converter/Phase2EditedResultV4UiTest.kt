package com.example.video_converter

import android.content.Intent
import android.content.pm.ApplicationInfo
import android.os.Build
import android.os.SystemClock
import android.util.Log
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.*
import org.json.JSONObject
import org.json.JSONArray
import org.junit.*
import org.junit.Assert.*
import org.junit.runner.RunWith
import java.io.File
import java.nio.file.Files
import java.security.MessageDigest
import java.time.Duration
import java.time.Instant

/** Source-only observer for one current normal-main edit. Host owns preflight,
 * exact APK/data preservation and restoration, including every failure path.
 * Never install/clear/reseed/delete/retry/export or touch the donor here. */
@RunWith(AndroidJUnit4::class)
class Phase2EditedResultV4UiTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context get() = instrumentation.targetContext
    private val device = UiDevice.getInstance(instrumentation)
    private val source = "6d1c680a536ec73bd6fd5bae662fa2e9282b543f"
    private val apkSHA = "8c734902c7f714fbda388b06f461a09b2adf33b6fe2350bb6d93fe86718d4bde"
    private val compileSHA = "4ec0999221d59ef838d21494e240278befc4090a7860f91d477cd4819b364315"
    private val fixtureSHA = "a306fc5eae66d96bf2cad6ea85e1be713e154b09c6acb9c2e255da9eb8dc58af"
    private val fixtureName = "01 Local video.mp4"
    private val fixtureBytes = 111399L
    private lateinit var evidence: File
    private lateinit var run: String
    private var started = 0L
    private var priorJobs = emptyMap<String, String>()
    private var priorInputs = emptySet<String>()
    private var providerOpensBefore = -1
    private var inputAttempt = ""
    private var jobID = ""
    private var resultSHA = ""
    private val stages = listOf("importedSource", "reviewedSetupBeforeStart", "committedResult", "inspectedOutput", "doneReturnedLibrary")

    private fun hash(file: File): String {
        check(file.isFile && !Files.isSymbolicLink(file.toPath()))
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { stream ->
            val buffer = ByteArray(65536)
            while (true) { val n = stream.read(buffer); if (n < 0) break; digest.update(buffer, 0, n) }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }
    private fun hash(bytes: ByteArray) = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
    private fun hex(value: String, length: Int) = value.matches(Regex("[a-f0-9]{$length}"))
    private fun keys(json: JSONObject) = json.keys().asSequence().toSet()
    private fun flag(json: JSONObject, key: String) = json.opt(key) is Boolean && json.get(key) == true
    private fun equalJSON(a: Any?, b: Any?): Boolean = when {
        a is JSONObject && b is JSONObject -> keys(a) == keys(b) && keys(a).all { equalJSON(a.get(it), b.get(it)) }
        a is JSONArray && b is JSONArray -> a.length() == b.length() && (0 until a.length()).all { equalJSON(a.get(it), b.get(it)) }
        else -> a == b
    }
    private fun json(file: File): JSONObject {
        check(file.canonicalFile == file.absoluteFile && file.isFile && !Files.isSymbolicLink(file.toPath()))
        check(file.length() > 0 && file.length() <= 65536)
        return JSONObject(file.readText(Charsets.UTF_8))
    }
    private fun owned(relative: String): File {
        require(!relative.startsWith('/') && relative.split('/').none { it.isEmpty() || it == "." || it == ".." })
        val base = context.filesDir.canonicalFile // Android's trusted Context path may contain platform aliases.
        var current = base
        require(base.isDirectory && !Files.isSymbolicLink(base.toPath()))
        for (part in relative.split('/')) { current = File(current, part); require(!Files.isSymbolicLink(current.toPath())) }
        require(current.canonicalPath.startsWith(base.path + "/"))
        return current
    }
    private fun jobs(): Map<String, JSONObject> = owned("jobs").listFiles().orEmpty().filter { it.extension == "json" }
        .associate { it.nameWithoutExtension to json(it) }
    private fun jobHashes() = owned("jobs").listFiles().orEmpty().filter { it.extension == "json" }
        .associate { it.nameWithoutExtension to hash(it) }
    private fun inputs(): Set<String> = owned("inputs").listFiles().orEmpty().map {
        check(it.isDirectory && !Files.isSymbolicLink(it.toPath()) && it.name.startsWith("import-")); it.name
    }.toSet()
    private fun ownForeground() = check(device.currentPackageName == context.packageName) { "Unrelated foreground application" }
    private fun labels(label: String): List<UiObject2> = (
        device.findObjects(By.pkg(context.packageName).desc(label)) + device.findObjects(By.pkg(context.packageName).text(label))
    ).distinctBy { it.visibleBounds.toShortString() + it.className + it.contentDescription + it.text }
    private fun actions(label: String): List<UiObject2> = labels(label).filter { it.isEnabled && it.isClickable && it.visibleBounds.height() >= 40 }
    private fun has(label: String) = labels(label).any { it.visibleBounds.height() > 0 }
    private fun await(label: String, timeout: Long = 90000, condition: () -> Boolean) {
        val until = SystemClock.elapsedRealtime() + timeout
        while (SystemClock.elapsedRealtime() < until) { if (condition()) return; SystemClock.sleep(100) }
        capture("timeout"); throw AssertionError(label)
    }
    private fun action(label: String): UiObject2 {
        ownForeground()
        for (direction in listOf(Direction.DOWN, Direction.UP)) repeat(12) {
            val matches = actions(label); check(matches.size <= 1) { "Ambiguous own action: $label" }
            if (matches.size == 1) return matches.single()
            val scrolls = device.findObjects(By.pkg(context.packageName).scrollable(true))
            check(scrolls.size <= 1) { "Ambiguous current-route scroll view" }
            if (scrolls.size == 1) scrolls.single().scroll(direction, .4f)
            device.waitForIdle(300); ownForeground()
        }
        capture("missing-action"); throw AssertionError("Missing exact enabled own-app action: $label")
    }
    private fun measured(label: String) {
        for (direction in listOf(Direction.DOWN, Direction.UP)) repeat(12) {
            ownForeground(); if (has(label)) return
            val scrolls = device.findObjects(By.pkg(context.packageName).scrollable(true))
            check(scrolls.size <= 1); if (scrolls.size == 1) scrolls.single().scroll(direction, .35f)
            device.waitForIdle(300)
        }
        capture("missing-fact"); throw AssertionError("Exact measured fact unavailable: $label")
    }
    private fun capture(name: String) {
        if (!::evidence.isInitialized) return
        device.dumpWindowHierarchy(File(evidence, "$name.xml")); check(device.takeScreenshot(File(evidence, "$name.png")))
    }
    private fun assertPriorJobs() {
        val current = jobHashes()
        for ((id, digest) in priorJobs) assertEquals("Prior job changed: $id", digest, current[id])
        assertTrue("Only one newly admitted job permitted", (current.keys - priorJobs.keys).size <= 1)
    }
    private fun library() {
        await("Loaded selected Library", 45000) {
            ownForeground()
            val tabs = (actions("Library\nTab 1 of 3") + actions("Library\\nTab 1 of 3")).distinctBy { it.visibleBounds.toShortString() }
            tabs.size == 1 && tabs.single().isSelected && tabs.single().visibleBounds.top > device.displayHeight * .75 &&
                actions("Add media").size == 1 && !device.hasObject(By.pkg(context.packageName).descStartsWith("Loading saved jobs")) &&
                !device.hasObject(By.pkg(context.packageName).textStartsWith("Loading saved jobs"))
        }
    }

    @Before fun launch() {
        val args = InstrumentationRegistry.getArguments()
        assertEquals("current-source-single-edit-explicit-start-v4", args.getString("phase2EditedPermit"))
        assertEquals("emulator-5592", args.getString("phase2EditedSerial")) // Host must bind the actual ADB/QEMU endpoint too.
        assertEquals("video_converter_phase0_16kb", device.executeShellCommand("getprop ro.boot.qemu.avd_name").trim())
        assertEquals("1", device.executeShellCommand("getprop ro.kernel.qemu").trim())
        assertEquals("16384", device.executeShellCommand("getconf PAGE_SIZE").trim())
        assertTrue(Build.VERSION.SDK_INT >= 33)
        assertEquals("com.example.video_converter", context.packageName)
        assertTrue(context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0)
        assertEquals(apkSHA, hash(File(context.applicationInfo.sourceDir)))
        run = checkNotNull(args.getString("phase2EditedCaseRun")); require(hex(run, 32))
        val raw = checkNotNull(args.getString("phase2EditedBinding")); require(raw.toByteArray().size <= 16384)
        val binding = JSONObject(raw)
        assertEquals(setOf("caseRun", "productSource", "apkSHA256", "compileBindingSHA256", "fixtureSHA256", "receiverBaselineManifestSHA256", "donorBaselineManifestSHA256", "receiverPriorFileCount", "donorPriorFileCount", "providerOpensBefore", "preflightPassed"), keys(binding))
        assertEquals(run, binding.getString("caseRun")); assertEquals(source, binding.getString("productSource"))
        assertEquals(apkSHA, binding.getString("apkSHA256")); assertEquals(compileSHA, binding.getString("compileBindingSHA256"))
        assertEquals(fixtureSHA, binding.getString("fixtureSHA256")); assertTrue(flag(binding, "preflightPassed"))
        for (key in listOf("receiverBaselineManifestSHA256", "donorBaselineManifestSHA256")) require(hex(binding.getString(key), 64))
        assertTrue("Fresh root-declared retained baseline must include prior cases", binding.getInt("receiverPriorFileCount") >= 1858)
        assertEquals(21, binding.getInt("donorPriorFileCount"))
        providerOpensBefore = binding.getInt("providerOpensBefore")
        assertTrue("Fresh root-declared provider counter must be incrementable", providerOpensBefore >= 18 && providerOpensBefore < Int.MAX_VALUE)
        // Enumeration calls fixture() for every provider row. All four backing
        // files must already exist, preventing even synthetic provider reseeding.
        val backing = mapOf(
            "input-provider-fixture.mp4" to fixtureSHA,
            "input-provider-recovery.mp4" to "de84eac4e11d7212c40aadd88545f2e9721c8cbc2abe5f576669f6f3f5ee5ef8",
            "input-provider-tone.wav" to "86ce8cac06f33fcae21d69cc4bab502157d25bdf5044d1e06781e83415f15f99",
            "input-provider-silent.mp4" to "8c231772ebe2d8553d52248277b0de6033cb05ee5d95e8ccccd969a4cff4d659")
        for ((name, digest) in backing) assertEquals("Preexisting provider backing required: $name", digest, hash(File(context.cacheDir, name)))
        assertEquals(fixtureBytes, File(context.cacheDir, "input-provider-fixture.mp4").length())
        assertEquals(providerOpensBefore.toString(), owned("input-provider-opens.txt").readText())
        assertEquals("1", owned("input-provider-cancellations.txt").readText())
        assertTrue(jobs().values.none { it.getString("state") in setOf("inspecting", "processing", "validating") })
        priorJobs = jobHashes(); priorInputs = inputs()
        val external = checkNotNull(context.getExternalFilesDir(null)).canonicalFile
        check(external.isDirectory && !Files.isSymbolicLink(external.toPath()))
        val parent = File(external, "phase2-android-edited")
        check(!Files.isSymbolicLink(parent.toPath()) && parent.canonicalFile == parent.absoluteFile)
        val fresh = File(parent, run); check(!fresh.exists()); check(fresh.mkdirs())
        check(fresh.canonicalFile == fresh.absoluteFile)
        evidence = fresh // Teardown cannot write into a rejected preexisting run.
        for (stage in stages) check(!File(evidence, "$stage-host-ack.json").exists())
        started = SystemClock.elapsedRealtime()
        context.startActivity(context.packageManager.getLaunchIntentForPackage(context.packageName)!!
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK))
        assertTrue(device.wait(Until.hasObject(By.pkg(context.packageName)), 30000))
        library(); capture("initial-library")
    }
    @After fun retain() {
        if (!::evidence.isInitialized) return
        capture("final")
        assertPriorJobs()
        for ((name, digest) in mapOf("input-provider-fixture.mp4" to fixtureSHA,
            "input-provider-recovery.mp4" to "de84eac4e11d7212c40aadd88545f2e9721c8cbc2abe5f576669f6f3f5ee5ef8",
            "input-provider-tone.wav" to "86ce8cac06f33fcae21d69cc4bab502157d25bdf5044d1e06781e83415f15f99",
            "input-provider-silent.mp4" to "8c231772ebe2d8553d52248277b0de6033cb05ee5d95e8ccccd969a4cff4d659"))
            assertEquals(digest, hash(File(context.cacheDir, name)))
        // Host retains all archives and restores exact normal/test APKs. Never
        // delete imported inputs, new jobs, cache or provider files on failure.
    }
    /** A source-bound picker entry, with no scrolling through a moving modal.
     * HomePage Add media starts Photos directly. Its separate Browse files
     * button is the Files entry; saved Library alone uses chooseMedia's sheet.
     * Bounds must remain unchanged for 400 ms before the single physical tap.
     */
    private fun stablePickerAction(label: String, requireSheetPair: Boolean = false): android.graphics.Rect {
        var previous: android.graphics.Rect? = null
        var unchangedSince = 0L
        var result: android.graphics.Rect? = null
        await("Stable exact picker entry: $label", 15000) {
            ownForeground()
            try {
                val matches = actions(label)
                check(matches.size <= 1) { "Ambiguous picker action: $label" }
                val frame = matches.singleOrNull()?.visibleBounds
                var paired = true
                if (requireSheetPair) {
                    val photos = actions("Photos & videos")
                    check(photos.size <= 1) { "Ambiguous Photos sheet action" }
                    val photo = photos.singleOrNull()?.visibleBounds
                    paired = frame != null && photo != null &&
                        photo.width() > 0 && photo.height() >= 40 &&
                        frame.left == photo.left && frame.right == photo.right &&
                        photo.bottom <= frame.top && !has("Preparing file access")
                }
                val now = SystemClock.elapsedRealtime()
                if (frame != null && frame.width() > 0 && frame.height() >= 40 && paired) {
                    if (frame != previous) {
                        previous = android.graphics.Rect(frame)
                        unchangedSince = now
                    }
                    if (now - unchangedSince >= 400) result = android.graphics.Rect(frame)
                } else {
                    previous = null; unchangedSince = now; result = null
                }
                result != null
            } catch (_: StaleObjectException) {
                previous = null; result = null; false
            }
        }
        val frame = checkNotNull(result)
        ownForeground()
        val current = actions(label)
        check(current.size == 1 && current.single().visibleBounds == frame)
        return frame
    }
    private fun enterFiles() {
        library()
        if (has("What do you want to make?")) {
            check(actions("Browse files").size == 1) { "First-run Files entry missing" }
            val frame = stablePickerAction("Browse files")
            check(has("What do you want to make?"))
            assertTrue(device.click(frame.centerX(), frame.centerY()))
        } else {
            check(actions("Browse files").isEmpty()) { "Mixed first-run/saved Library state" }
            val add = stablePickerAction("Add media")
            assertTrue(device.click(add.centerX(), add.centerY()))
            val files = stablePickerAction("Files", requireSheetPair = true)
            assertTrue(device.click(files.centerX(), files.centerY()))
        }
    }
    private fun pickExistingFixture() {
        enterFiles()
        val picker = "com.google.android.documentsui"
        val drawer = device.wait(Until.findObject(By.pkg(picker).desc("Show roots")), 15000)
            ?: device.findObject(By.pkg(picker).desc("Show navigation drawer")) ?: error("Files drawer missing")
        check(device.currentPackageName == picker); drawer.click()
        val selector = By.res("android:id/title").text("Converter test media")
            .hasAncestor(By.res("$picker:id/roots_list"))
        var prior: android.graphics.Rect? = null
        var stable: android.graphics.Rect? = null
        await("Exact synthetic provider root settles", 10000) {
            check(device.currentPackageName == picker)
            val roots = device.findObjects(selector); check(roots.size <= 1)
            try {
                val frame = roots.singleOrNull()?.visibleBounds
                val ready = frame != null && frame.width() > 0 && frame.height() > 0 && frame == prior
                prior = frame?.let { android.graphics.Rect(it) }
                if (ready) stable = android.graphics.Rect(frame!!)
                ready
            } catch (_: StaleObjectException) { prior = null; false }
        }
        val frame = checkNotNull(stable); check(device.currentPackageName == picker)
        assertTrue(device.click(frame.centerX(), frame.centerY())) // One measured root tap, never retry a sent tap.
        assertTrue(device.wait(Until.gone(By.res("$picker:id/roots_list")), 10000))
        assertTrue(device.wait(Until.hasObject(By.pkg(picker).text(fixtureName)), 10000))
        val rows = device.findObjects(By.pkg(picker).text(fixtureName)); assertEquals(1, rows.size)
        rows.single().click()
        await("Verified imported copy and actual task chooser") {
            if (device.currentPackageName == picker) false else {
                ownForeground(); has("Imported copy verified. Your original stays unchanged.") && has("What do you want to make?")
            }
        }
        val added = inputs() - priorInputs; assertEquals(1, added.size)
        inputAttempt = added.single().removePrefix("import-")
        val receipt = json(owned("inputs/import-$inputAttempt/input.json"))
        assertEquals(setOf("schemaVersion", "attempt", "kind", "file", "bytes", "sha256", "displayName"), keys(receipt))
        assertEquals(1, receipt.getInt("schemaVersion")); assertEquals(inputAttempt, receipt.getString("attempt"))
        assertEquals("source.media", receipt.getString("file")); assertEquals("files", receipt.getString("kind"))
        assertEquals(fixtureName, receipt.getString("displayName")); assertEquals(fixtureBytes, receipt.getLong("bytes"))
        assertEquals(fixtureSHA, receipt.getString("sha256")); assertEquals(fixtureSHA, hash(owned("inputs/import-$inputAttempt/source.media")))
        val journal = json(owned("input-attempts/$inputAttempt.json"))
        assertEquals(setOf("schemaVersion", "attempt", "kind", "phase", "error"), keys(journal))
        assertEquals(1, journal.getInt("schemaVersion")); assertEquals(inputAttempt, journal.getString("attempt"))
        assertEquals("files", journal.getString("kind")); assertEquals("staged", journal.getString("phase")); assertTrue(journal.isNull("error"))
        val ledger = json(owned("input-retention/$inputAttempt.json"))
        assertEquals(inputAttempt, ledger.getString("attempt")); assertEquals(fixtureSHA, ledger.getString("sha256"))
        assertEquals(fixtureBytes, ledger.getLong("bytes")); assertFalse(ledger.getBoolean("expired"))
        assertEquals(Duration.ofDays(7), Duration.between(Instant.parse(ledger.getString("startedAt")), Instant.parse(ledger.getString("expiresAt"))))
        assertEquals((providerOpensBefore + 1).toString(), owned("input-provider-opens.txt").readText()); assertEquals(priorJobs.keys, jobs().keys)
        capture("verified-import-no-job"); checkpoint("importedSource")
    }
    private fun trim(label: String, title: String, value: String, appliedLabel: String) {
        action(label).click(); await(title) { ownForeground(); has(title) }
        val fields = device.findObjects(By.pkg(context.packageName).clazz("android.widget.EditText").enabled(true)); assertEquals(1, fields.size)
        fields.single().text = value; action("Apply").click()
        await("Trim dialog closes and reviewed bound is current", 15000) {
            ownForeground()
            !has(title) && device.findObjects(By.pkg(context.packageName).clazz("android.widget.EditText").enabled(true)).isEmpty() &&
                actions(appliedLabel).size == 1
        }
    }
    private fun reviewedSetup() {
        val choice = "Trim, rotate or mute\nReview edits, then convert to MP4 with standard quality settings."
        val escaped = choice.replace("\n", "\\n")
        var exact: UiObject2? = null
        search@ for (direction in listOf(Direction.DOWN, Direction.UP)) {
            for (step in 0 until 10) {
                ownForeground()
                val found = (actions(choice) + actions(escaped)).distinctBy { it.visibleBounds.toShortString() }
                check(found.size <= 1)
                if (found.size == 1) { exact = found.single(); break@search }
                device.findObject(By.pkg(context.packageName).scrollable(true))?.scroll(direction, .4f)
            }
        }
        checkNotNull(exact).click(); await("Current reviewed Setup") { ownForeground(); has("Ready to convert.") && actions("Convert to MP4").size == 1 }
        trim("Start 0:00.000", "Trim start", "0.5", "Start 0:00.500")
        trim("End 0:03.000", "Trim end", "2.5", "End 0:02.500")
        action("Rotate").click()
        await("Fresh applied 90 degree rotation", 15000) { ownForeground(); actions("Rotate · 90°").size == 1 }
        val sound = action("No sound"); assertFalse("Fresh standard request starts with sound", sound.isSelected); sound.click()
        await("Fresh No sound selected after one toggle", 15000) {
            ownForeground()
            val current = actions("No sound"); check(current.size <= 1)
            current.size == 1 && current.single().isSelected
        }
        action("Start 0:00.500"); action("End 0:02.500"); action("Rotate · 90°")
        assertEquals(priorJobs.keys, jobs().keys); assertPriorJobs()
        val start = action("Convert to MP4")
        assertTrue("Explicit Start is the unique sticky Setup action", start.visibleBounds.top > device.displayHeight * .75)
        capture("reviewed-half-to-two-half-rotate-mute-no-job"); checkpoint("reviewedSetupBeforeStart")
        // Admission is one explicit tap after fresh source/edits/no-job host ACK.
        action("Convert to MP4").click()
    }
    private fun verifyNewResult(): JSONObject {
        await("Exactly one committed completed edited job", 180000) {
            val new = jobs().filterKeys { it !in priorJobs }; check(new.size <= 1)
            new.size == 1 && new.values.single().getString("state") == "completed"
        }
        val job = jobs().filterKeys { it !in priorJobs }.values.single(); jobID = job.getString("id")
        assertEquals(2, job.getInt("schemaVersion")); assertEquals(1, job.getInt("runCount")); assertEquals(1, job.getInt("encodeAttempts"))
        assertEquals("inputs/import-$inputAttempt/source.media", job.getString("inputPath"))
        assertEquals(fixtureBytes, job.getLong("sourceBytes")); assertEquals(fixtureSHA, job.getString("sourceSha256"))
        assertEquals("none", job.getString("exportState")); assertTrue(job.isNull("exportAttemptId"))
        val request = job.getJSONObject("request"); assertEquals("video", request.getString("operation"))
        val settings = request.getJSONObject("videoSettings"); assertTrue(settings.isNull("targetBytes"))
        assertTrue(job.isNull("compressionPreset")); assertFalse(settings.getBoolean("softwareEncoder"))
        assertEquals(30, settings.getInt("frameRate")); assertEquals(2000000, settings.getInt("videoBitrate"))
        val edits = settings.getJSONObject("edits")
        assertEquals(500000L, edits.getLong("trimStartUs")); assertEquals(2500000L, edits.getLong("trimEndUs"))
        assertEquals(1, edits.getInt("quarterTurns")); assertTrue(edits.getBoolean("mute"))
        assertFalse(edits.getBoolean("flipHorizontal")); assertFalse(edits.getBoolean("flipVertical"))
        val output = owned(job.getString("resultPath")); val artifact = json(File(output.parentFile, "artifact.json"))
        resultSHA = hash(output); assertEquals(resultSHA, job.getString("resultSha256")); assertEquals(resultSHA, artifact.getString("sha256"))
        assertEquals(output.length(), job.getLong("resultBytes")); assertEquals(output.length(), artifact.getLong("bytes"))
        assertEquals(fixtureSHA, artifact.getString("sourceSha256")); assertEquals(fixtureBytes, artifact.getLong("sourceBytes"))
        assertTrue("Artifact must retain the exact reviewed request", equalJSON(request, artifact.getJSONObject("request")))
        val actual = job.getJSONObject("actual")
        assertTrue("Artifact and job agree on committed measured output", equalJSON(actual, artifact.getJSONObject("actual")))
        val tracks = actual.getJSONArray("streams")
        val streams = (0 until tracks.length()).map { tracks.getJSONObject(it) }
        assertTrue(streams.none { it.getString("codec_type") == "audio" })
        val video = streams.single { it.getString("codec_type") == "video" }
        assertEquals("h264", video.getString("codec_name")); assertEquals(240, video.getInt("width")); assertEquals(320, video.getInt("height"))
        assertTrue(kotlin.math.abs(actual.getJSONObject("format").getString("duration").toDouble() - 2.0) <= .1)
        assertPriorJobs(); return job
    }
    private fun inspector() {
        val boundJobID = jobID; val boundResultSHA = resultSHA
        check(boundJobID.isNotEmpty() && hex(boundResultSHA, 64))
        action("Media details").click(); await("Media details") { ownForeground(); has("Media details") }
        measured("Duration: 2.000 s"); measured("Video 1 codec: h264")
        measured("Video 1 dimensions: 240 × 320 pixels (encoded)"); measured("Video 1 frame rate: 30.0 fps")
        measured("Audio: None"); capture("inspector-measured-two-second-portrait-silent")
        // Deliberately no Original scrolling or extra inspector actions in this slice.
        checkpoint("inspectedOutput"); device.pressBack()
        capture("inspector-return-before-persistent-result-guard")
        var prior: android.graphics.Rect? = null
        var stableSince = 0L
        await("Return to stable persistent Result app bar", 15000) {
            ownForeground()
            try {
                val titles = labels("Your result").filter {
                    val frame = it.visibleBounds
                    it.isEnabled && frame.width() > 0 && frame.height() > 0 &&
                        frame.left >= 0 && frame.right <= device.displayWidth &&
                        frame.top >= 0 && frame.bottom < device.displayHeight * .25
                }
                check(titles.size <= 1) { "Ambiguous persistent Result app bar" }
                val frame = titles.singleOrNull()?.visibleBounds
                val now = SystemClock.elapsedRealtime()
                if (frame == null || has("Media details")) {
                    prior = null; stableSince = now; false
                } else {
                    if (frame != prior) { prior = android.graphics.Rect(frame); stableSince = now }
                    now - stableSince >= 400
                }
            } catch (_: StaleObjectException) { prior = null; false }
        }
        // Inspector preserves the Result scroll offset. Its hero heading may be
        // offscreen; the pinned source-derived app bar and immutable receipt graph
        // establish the current route without scrolling or another UI action.
        val fresh = verifyNewResult()
        assertEquals(boundJobID, fresh.getString("id")); assertEquals(boundJobID, jobID)
        assertEquals(boundResultSHA, resultSHA)
        val receipt = json(owned("inputs/import-$inputAttempt/input.json"))
        assertEquals(setOf("schemaVersion", "attempt", "kind", "file", "bytes", "sha256", "displayName"), keys(receipt))
        assertEquals(1, receipt.getInt("schemaVersion")); assertEquals(inputAttempt, receipt.getString("attempt"))
        assertEquals("files", receipt.getString("kind")); assertEquals("source.media", receipt.getString("file"))
        assertEquals(fixtureName, receipt.getString("displayName")); assertEquals(fixtureBytes, receipt.getLong("bytes"))
        assertEquals(fixtureSHA, receipt.getString("sha256"))
        assertEquals(fixtureSHA, hash(owned("inputs/import-$inputAttempt/source.media")))
        capture("inspector-return-stable-result-and-same-job-receipt")
    }
    private fun checkpoint(stage: String) {
        require(stage in stages); assertPriorJobs()
        val ack = File(evidence, "$stage-host-ack.json"); check(!ack.exists() && !Files.isSymbolicLink(ack.toPath()))
        val marker = JSONObject().put("caseRun", run).put("productSource", source).put("apkSHA256", apkSHA)
            .put("stage", stage).put("elapsedMs", SystemClock.elapsedRealtime() - started)
            .put("fixtureSHA256", fixtureSHA).put("inputAttempt", inputAttempt).put("jobID", jobID).put("resultSHA256", resultSHA)
            .put("exportConfirmationTaken", false).put("viewerLaunchClaim", false).put("visualReviewClaim", false)
        val bytes = marker.toString().toByteArray(Charsets.UTF_8); val markerSHA = hash(bytes)
        val path = File(evidence, "$stage-observed.json"); val temp = File(evidence, "$stage-observed.pending")
        check(!path.exists() && temp.createNewFile()); temp.writeBytes(bytes); check(temp.renameTo(path))
        Log.i("Phase2Edited", "PHASE2_ANDROID_EDITED_OBSERVED ${marker}")
        await("Fresh immutable-source host checkpoint $stage", 30000) {
            if (!ack.exists()) false else {
                val a = json(ack)
                assertEquals(setOf("caseRun", "productSource", "apkSHA256", "stage", "markerSHA256", "hostAuditPassed", "priorReceiverProtectedPreserved", "donorUnchanged", "oldJobsResultsInputsExportsQueueUnchanged", "typedStageAdditionsVerified", "cacheChangesRecognizedOnly"), keys(a))
                assertEquals(run, a.getString("caseRun")); assertEquals(source, a.getString("productSource"))
                assertEquals(apkSHA, a.getString("apkSHA256")); assertEquals(stage, a.getString("stage")); assertEquals(markerSHA, a.getString("markerSHA256"))
                for (key in listOf("hostAuditPassed", "priorReceiverProtectedPreserved", "donorUnchanged", "oldJobsResultsInputsExportsQueueUnchanged", "typedStageAdditionsVerified", "cacheChangesRecognizedOnly")) assertTrue(flag(a, key))
                true
            }
        }
    }

    @Test fun currentFilesEntryFreeEditExplicitStartMeasuredResultAndDoneEquivalentToLibraryV4() {
        pickExistingFixture(); reviewedSetup(); verifyNewResult()
        await("Actual completed processing UI") { ownForeground(); has("Conversion complete") && actions("View result").size == 1 }
        action("View result").click(); await("Current verified Result") { ownForeground(); has("Open video") }
        action("Open video") // Presence only: never launch platform viewer.
        capture("new-current-result-before-inspector"); checkpoint("committedResult")
        inspector()
        // Android MaterialPageRoute has no literal Done. This existing action
        // calls the identical guarded ResultView._done / LibraryReturnScope.
        action("Convert another file").click(); library(); capture("done-equivalent-selected-library")
        verifyNewResult(); assertEquals((providerOpensBefore + 1).toString(), owned("input-provider-opens.txt").readText())
        assertEquals("1", owned("input-provider-cancellations.txt").readText()); checkpoint("doneReturnedLibrary")
    }
}
