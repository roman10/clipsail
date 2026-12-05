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

/** V3 retries only stale, read-only observations with freshly queried nodes.
 * Open/Review/chooser/Start/Done clicks and scrolling stay outside retry blocks.
 * Source-only observer for one actual current normal-main cross-UID VIEW. Host owns preflight,
 * exact APK/data preservation and restoration, including every failure path.
 * Never install/clear/reseed/delete/retry/export or mutate donor storage here. Only its real Open With UI may append its own events. */
@RunWith(AndroidJUnit4::class)
class Phase2CurrentViewResultUiTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context get() = instrumentation.targetContext
    private val device = UiDevice.getInstance(instrumentation)
    private val source = "6d1c680a536ec73bd6fd5bae662fa2e9282b543f"
    private val apkSHA = "8c734902c7f714fbda388b06f461a09b2adf33b6fe2350bb6d93fe86718d4bde"
    private val compileSHA = "4ec0999221d59ef838d21494e240278befc4090a7860f91d477cd4819b364315"
    private val fixtureSHA = "a306fc5eae66d96bf2cad6ea85e1be713e154b09c6acb9c2e255da9eb8dc58af"
    private val fixtureName = "Generated shared clip.mp4"
    private val fixtureBytes = 111399L
    private lateinit var evidence: File
    private lateinit var run: String
    private lateinit var providerOpensBefore: String
    private lateinit var donorCandidateSHA: String
    private lateinit var donorPrefixSHA: String
    private var donorPrefixBytes = 0L
    private var resolverSelected = false
    private val resolverLabel = "ClipSail Dev" // Actual retained 6d APK aapt badging and Debug resValue.
    private val resolvedComponent = "com.example.video_converter/com.example.video_converter.MainActivity"
    private var started = 0L
    private var priorJobs = emptyMap<String, String>()
    private var priorInputs = emptySet<String>()
    private var inputAttempt = ""
    private var jobID = ""
    private var resultSHA = ""
    private val stages = listOf("stagedArrivalBeforeReview", "reviewedSharedSource", "reviewedSetupBeforeStart", "committedResult", "doneReturnedLibrary")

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
    private fun labels(label: String): List<UiObject2> = SharingV3Observation.read { (
        device.findObjects(By.pkg(context.packageName).desc(label)) + device.findObjects(By.pkg(context.packageName).text(label))
    ).distinctBy { it.visibleBounds.toShortString() + it.className + it.contentDescription + it.text } }
    private fun actions(label: String): List<UiObject2> = SharingV3Observation.read { labels(label).filter { it.isEnabled && it.isClickable && it.visibleBounds.height() >= 40 } }
    private fun has(label: String) = SharingV3Observation.read { labels(label).any { it.visibleBounds.height() > 0 } }
    private fun await(label: String, timeout: Long = 90000, condition: () -> Boolean) {
        val until = SystemClock.elapsedRealtime() + timeout
        while (SystemClock.elapsedRealtime() < until) { if (SharingV3Observation.read { condition() }) return; SystemClock.sleep(100) }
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
        assertEquals("current-source-single-view-explicit-start-v1", args.getString("phase2ViewPermit"))
        assertEquals("emulator-5592", args.getString("phase2ViewSerial")) // Host must bind the actual ADB/QEMU endpoint too.
        assertEquals("video_converter_phase0_16kb", device.executeShellCommand("getprop ro.boot.qemu.avd_name").trim())
        assertEquals("1", device.executeShellCommand("getprop ro.kernel.qemu").trim())
        assertEquals("16384", device.executeShellCommand("getconf PAGE_SIZE").trim())
        assertTrue(Build.VERSION.SDK_INT >= 33)
        assertEquals("com.example.video_converter", context.packageName)
        assertTrue(context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0)
        assertEquals(apkSHA, hash(File(context.applicationInfo.sourceDir)))
        run = checkNotNull(args.getString("phase2ViewCaseRun")); require(hex(run, 32))
        val raw = checkNotNull(args.getString("phase2ViewBinding")); require(raw.toByteArray().size <= 16384)
        val binding = JSONObject(raw)
        assertEquals(setOf("caseRun", "productSource", "apkSHA256", "compileBindingSHA256", "fixtureSHA256", "receiverBaselineManifestSHA256", "donorBaselineManifestSHA256", "receiverPriorFileCount", "donorPriorFileCount", "donorAPK_SHA256", "donorOriginalSHA256", "donorOriginalBytes", "donorEventsPrefixSHA256", "donorEventsPrefixBytes", "receiverUID", "donorUID", "receiverProviderOpensBefore", "preflightPassed", "donorOriginalAPK_SHA256", "receiverAppLabel", "inboundAction", "resolvedReceiverComponent"), keys(binding))
        assertEquals(run, binding.getString("caseRun")); assertEquals(source, binding.getString("productSource"))
        assertEquals(apkSHA, binding.getString("apkSHA256")); assertEquals(compileSHA, binding.getString("compileBindingSHA256"))
        assertEquals(fixtureSHA, binding.getString("fixtureSHA256")); assertTrue(flag(binding, "preflightPassed"))
        for (key in listOf("receiverBaselineManifestSHA256", "donorBaselineManifestSHA256")) require(hex(binding.getString(key), 64))
        assertTrue("Fresh root baseline must retain all current 1900 files", binding.getInt("receiverPriorFileCount") >= 1900); assertEquals(21, binding.getInt("donorPriorFileCount"))
        assertEquals("1d238090ded984b9ca30766eb8ac06bd89680c4ee3dc68bd287e7a00a4e766d3", binding.getString("donorOriginalAPK_SHA256"))
        donorCandidateSHA = binding.getString("donorAPK_SHA256"); require(hex(donorCandidateSHA,64))
        assertNotEquals(binding.getString("donorOriginalAPK_SHA256"), donorCandidateSHA)
        assertEquals(resolverLabel,binding.getString("receiverAppLabel")); assertEquals(Intent.ACTION_VIEW,binding.getString("inboundAction"))
        assertEquals(resolvedComponent,binding.getString("resolvedReceiverComponent"))
        assertEquals(fixtureSHA, binding.getString("donorOriginalSHA256")); assertEquals(fixtureBytes, binding.getLong("donorOriginalBytes"))
        // The host hashes the exact retained donor log before this new delivery.
        // Earlier genuine deliveries stay in the prefix; never reset/reseed it.
        require(hex(binding.getString("donorEventsPrefixSHA256"), 64))
        require(binding.getLong("donorEventsPrefixBytes") in 1299L..65536L)
        donorPrefixSHA = binding.getString("donorEventsPrefixSHA256"); donorPrefixBytes = binding.getLong("donorEventsPrefixBytes")
        assertEquals(10221, binding.getInt("receiverUID")); assertEquals(10213, binding.getInt("donorUID"))
        assertEquals(android.os.Process.myUid(), binding.getInt("receiverUID"))
        providerOpensBefore = binding.getString("receiverProviderOpensBefore")
        require(providerOpensBefore.matches(Regex("[0-9]{1,8}")) && providerOpensBefore.toInt() >= 18)
        // Enumeration calls fixture() for every provider row. All four backing
        // files must already exist, preventing even synthetic provider reseeding.
        val backing = mapOf(
            "input-provider-fixture.mp4" to fixtureSHA,
            "input-provider-recovery.mp4" to "de84eac4e11d7212c40aadd88545f2e9721c8cbc2abe5f576669f6f3f5ee5ef8",
            "input-provider-tone.wav" to "86ce8cac06f33fcae21d69cc4bab502157d25bdf5044d1e06781e83415f15f99",
            "input-provider-silent.mp4" to "8c231772ebe2d8553d52248277b0de6033cb05ee5d95e8ccccd969a4cff4d659")
        for ((name, digest) in backing) assertEquals("Preexisting provider backing required: $name", digest, hash(File(context.cacheDir, name)))
        assertEquals(fixtureBytes, File(context.cacheDir, "input-provider-fixture.mp4").length())
        assertEquals(providerOpensBefore, owned("input-provider-opens.txt").readText())
        assertEquals("1", owned("input-provider-cancellations.txt").readText())
        assertTrue(jobs().values.none { it.getString("state") in setOf("inspecting", "processing", "validating") })
        priorJobs = jobHashes(); priorInputs = inputs()
        val external = checkNotNull(context.getExternalFilesDir(null)).canonicalFile
        check(external.isDirectory && !Files.isSymbolicLink(external.toPath()))
        val parent = File(external, "phase2-android-view")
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
    private fun receiveActualView() {
        // Real donor UI creates an implicit package-restricted VIEW, not a receiver injection.
        // Host must prove the exact preexisting original+stable event prefix BEFORE launch.
        context.startActivity(Intent().setComponent(android.content.ComponentName(
            "dev.clipsail.senddonor", "dev.clipsail.senddonor.OpenWithActivity"))
            .putExtra("delivery", run).putExtra("eventsPrefixBytes",donorPrefixBytes)
            .putExtra("eventsPrefixSHA256",donorPrefixSHA).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        assertTrue(device.wait(Until.hasObject(By.pkg("dev.clipsail.senddonor")),15000))
        val buttons=SharingV3Observation.read { device.findObjects(By.pkg("dev.clipsail.senddonor").text("Open generated clip with ClipSail"))
            .filter { it.isEnabled && it.isClickable && it.visibleBounds.height()>=40 } }
        assertEquals(1,buttons.size);buttons.single().click() // Never inside an observation retry.
        val until=SystemClock.elapsedRealtime()+15000
        var target:UiObject2?=null
        var priorFrame:android.graphics.Rect?=null
        var stableSince=0L
        while(SystemClock.elapsedRealtime()<until && device.currentPackageName!=context.packageName) {
            val foreground=device.currentPackageName
            check(foreground in setOf("dev.clipsail.senddonor","android","com.android.intentresolver")) { "Unrelated Open With foreground" }
            if(foreground!="dev.clipsail.senddonor") {
                val candidate=SharingV3Observation.read {
                    val labels=(device.findObjects(By.pkg(foreground).text(resolverLabel))+device.findObjects(By.pkg(foreground).desc(resolverLabel)))
                        .distinctBy { it.visibleBounds.toShortString() }
                    check(labels.size<=1) { "Ambiguous owned resolver label" }
                    labels.singleOrNull()?.let { label ->
                        var row:UiObject2?=label
                        while(row!=null && !row!!.isClickable) row=row!!.parent
                        row?.takeIf { it.isEnabled && it.visibleBounds.width()>0 && it.visibleBounds.height()>0 &&
                            it.visibleBounds.contains(label.visibleBounds) && it.visibleBounds.left>=0 && it.visibleBounds.right<=device.displayWidth &&
                            it.visibleBounds.top>=0 && it.visibleBounds.bottom<=device.displayHeight }?.let { it to android.graphics.Rect(it.visibleBounds) }
                    }
                }
                val now=SystemClock.elapsedRealtime()
                if(candidate==null) { priorFrame=null;stableSince=now }
                else {
                    if(priorFrame!=candidate.second) { priorFrame=candidate.second;stableSince=now }
                    if(now-stableSince>=400) { target=candidate.first;break }
                }
            }
            SystemClock.sleep(100)
        }
        if(target!=null) { capture("view-resolver-before-selection"); target!!.click();resolverSelected=true }
        // Some OS versions directly launch the sole manifest match. No guessed coordinates or fallback actions.
        await("Real VIEW private receipt and ready banner") {
            if(device.currentPackageName!=context.packageName)false else has("Shared media is ready to review.")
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
        assertEquals(providerOpensBefore, owned("input-provider-opens.txt").readText()); assertEquals(priorJobs.keys, jobs().keys)
        capture("real-view-staged-no-job"); checkpoint("stagedArrivalBeforeReview")
        action("Review").click()
        await("Actual shared-source review") { ownForeground(); has("What would you like to do?") && has("Shared from another app") }
        reviewedSourceCard()
        val ledger = json(owned("input-retention/$inputAttempt.json"))
        assertEquals(inputAttempt, ledger.getString("attempt")); assertEquals(fixtureSHA, ledger.getString("sha256"))
        assertEquals(fixtureBytes, ledger.getLong("bytes")); assertFalse(ledger.getBoolean("expired"))
        assertEquals(Duration.ofDays(7), Duration.between(Instant.parse(ledger.getString("startedAt")), Instant.parse(ledger.getString("expiresAt"))))
        assertEquals(priorJobs.keys, jobs().keys)
        capture("shared-reviewed-filename-no-job"); checkpoint("reviewedSharedSource")
    }
    /** Require the exact provider name plus all measured source facts. */
    private fun reviewedSourceCard() {
        val facts = "111.4 KB · 00:03 · Video · 240p"
        val combined = "$fixtureName\n$facts"
        val escaped = combined.replace("\n", "\\n")
        fun visible(label: String) = labels(label).filter { it.visibleBounds.width() > 0 && it.visibleBounds.height() > 0 }
        for (direction in listOf(Direction.DOWN, Direction.UP)) repeat(12) {
            ownForeground()
            val merged = (visible(combined) + visible(escaped)).distinctBy { it.visibleBounds.toShortString() }
            check(merged.size <= 1) { "Ambiguous exact shared source card" }
            if (merged.size == 1) {
                Log.i("Phase2ViewV1", "PHASE2_ANDROID_SHARING_V3_SOURCE_CARD " + JSONObject()
                    .put("caseRun", run).put("shape", "merged").put("displayName", fixtureName)
                    .put("actualLabel", merged.single().contentDescription ?: merged.single().text).toString())
                return
            }
            // Compact SourceSummaryCard contains these two exact Text children.
            // Accept separate nodes only as one uniquely aligned adjacent pair.
            val names = visible(fixtureName); val metadata = visible(facts)
            check(names.size <= 1 && metadata.size <= 1) { "Ambiguous exact split source facts" }
            if (names.size == 1 && metadata.size == 1) {
                val name = names.single().visibleBounds; val detail = metadata.single().visibleBounds
                check(name.left == detail.left && name.bottom <= detail.top && detail.top - name.bottom <= 8)
                Log.i("Phase2ViewV1", "PHASE2_ANDROID_SHARING_V3_SOURCE_CARD " + JSONObject()
                    .put("caseRun", run).put("shape", "split").put("displayName", fixtureName)
                    .put("actualName", names.single().contentDescription ?: names.single().text)
                    .put("actualFacts", metadata.single().contentDescription ?: metadata.single().text).toString())
                return
            }
            val scrolls = device.findObjects(By.pkg(context.packageName).scrollable(true)); check(scrolls.size <= 1)
            if (scrolls.size == 1) scrolls.single().scroll(direction, .35f)
            device.waitForIdle(300)
        }
        capture("missing-fact"); throw AssertionError("Exact source name, bytes, duration and video dimensions unavailable")
    }
    /** The chooser is one merged action node, unlike Setup's short sticky
     * action. The exact estimate belongs only to this pinned 111399B/3s fixture. */
    private fun chooseExactSharedMP4() {
        val label = "Convert to MP4\nPlays on almost any device\n≈ 821.9 KB"
        val escaped = label.replace("\n", "\\n")
        fun rows(): List<UiObject2> {
            ownForeground()
            return (actions(label) + actions(escaped)).filter { it.className == "android.widget.Button" }
                .distinctBy { it.visibleBounds.toShortString() }
        }
        var previous: android.graphics.Rect? = null
        var stableSince = 0L
        var settled: android.graphics.Rect? = null
        await("Exact merged MP4 choice settles for 400ms", 15000) {
            ownForeground(); assertTrue(has("What would you like to do?")); assertTrue(has("Shared from another app"))
            assertEquals("Chooser must not admit a job", priorJobs.keys, jobs().keys)
            val matches = rows(); check(matches.size <= 1) { "Ambiguous exact shared MP4 choice" }
            val rect = matches.singleOrNull()?.visibleBounds
            if (rect == null || rect.width() <= 0 || rect.height() < 40) {
                previous = null; stableSince = 0L; false
            } else {
                val now = SystemClock.elapsedRealtime()
                if (rect != previous) { previous = android.graphics.Rect(rect); stableSince = now; false }
                else if (now - stableSince >= 400) { settled = android.graphics.Rect(rect); true }
                else false
            }
        }
        val expected = checkNotNull(settled)
        val fresh = rows(); assertEquals(1, fresh.size)
        val row = fresh.single(); assertEquals(expected, row.visibleBounds)
        val actualLabel = row.contentDescription ?: row.text ?: error("Merged chooser label missing")
        assertTrue(actualLabel == label || actualLabel == escaped)
        assertEquals(priorJobs.keys, jobs().keys)
        row.click() // One tap at the freshly re-queried exact merged row; never retry.
        Log.i("Phase2ViewV1", "PHASE2_ANDROID_SHARING_V3_CHOOSER " + JSONObject()
            .put("caseRun", run).put("productSource", source).put("actualLabel", actualLabel)
            .put("stableForAtLeastMs", 400).put("bounds", expected.toShortString())
            .put("tapInvocationCount", 1).toString())
    }
    private fun reviewedSetup() {
        chooseExactSharedMP4()
        await("Current unedited Setup") { ownForeground(); has("Ready to convert.") && actions("Convert to MP4").size == 1 }
        reviewedSourceCard()
        action("Start 0:00.000"); action("End 0:03.000"); action("Rotate")
        assertFalse(action("No sound").isSelected)
        assertEquals(priorJobs.keys, jobs().keys); assertPriorJobs()
        val start = action("Convert to MP4")
        assertTrue(start.visibleBounds.top > device.displayHeight * .75)
        capture("reviewed-unedited-shared-setup-no-job"); checkpoint("reviewedSetupBeforeStart")
        action("Convert to MP4").click() // Exactly one explicit Start, after fresh host ACK.
    }
    private fun verifyNewResult(): JSONObject {
        await("Exactly one committed completed shared job", 180000) {
            val new = jobs().filterKeys { it !in priorJobs }; check(new.size <= 1)
            new.size == 1 && new.values.single().getString("state") == "completed"
        }
        val job = jobs().filterKeys { it !in priorJobs }.values.single(); jobID = job.getString("id")
        assertEquals(1, job.getInt("schemaVersion")); assertFalse(job.has("snapshots")); assertEquals(1, job.getInt("runCount")); assertEquals(1, job.getInt("encodeAttempts"))
        assertEquals("inputs/import-$inputAttempt/source.media", job.getString("inputPath"))
        assertEquals(fixtureBytes, job.getLong("sourceBytes")); assertEquals(fixtureSHA, job.getString("sourceSha256"))
        assertEquals("none", job.getString("exportState")); assertTrue(job.isNull("exportAttemptId"))
        val request = job.getJSONObject("request"); assertEquals("video", request.getString("operation"))
        val settings = request.getJSONObject("videoSettings"); assertTrue(settings.isNull("targetBytes"))
        assertTrue(job.isNull("compressionPreset")); assertFalse(settings.getBoolean("softwareEncoder"))
        assertEquals(30, settings.getInt("frameRate")); assertEquals(2000000, settings.getInt("videoBitrate"))
        assertFalse("Identity edits are omitted by the schema-1 request", settings.has("edits"))
        val output = owned(job.getString("resultPath")); val artifact = json(File(output.parentFile, "artifact.json"))
        resultSHA = hash(output); assertEquals(resultSHA, job.getString("resultSha256")); assertEquals(resultSHA, artifact.getString("sha256"))
        assertEquals(output.length(), job.getLong("resultBytes")); assertEquals(output.length(), artifact.getLong("bytes"))
        assertEquals(fixtureSHA, artifact.getString("sourceSha256")); assertEquals(fixtureBytes, artifact.getLong("sourceBytes"))
        assertTrue("Artifact must retain the exact reviewed request", equalJSON(request, artifact.getJSONObject("request")))
        val actual = job.getJSONObject("actual")
        assertTrue("Artifact and job agree on committed measured output", equalJSON(actual, artifact.getJSONObject("actual")))
        val tracks = actual.getJSONArray("streams")
        val streams = (0 until tracks.length()).map { tracks.getJSONObject(it) }
        assertEquals("aac", streams.single { it.getString("codec_type") == "audio" }.getString("codec_name"))
        val video = streams.single { it.getString("codec_type") == "video" }
        assertEquals("h264", video.getString("codec_name")); assertEquals(320, video.getInt("width")); assertEquals(240, video.getInt("height"))
        assertTrue(kotlin.math.abs(actual.getJSONObject("format").getString("duration").toDouble() - 3.0) <= .1)
        assertPriorJobs(); return job
    }
    private fun checkpoint(stage: String) {
        require(stage in stages); assertPriorJobs()
        val beforeStart = stage in stages.take(3)
        if (beforeStart) assertEquals(priorJobs.keys, jobs().keys)
        val ack = File(evidence, "$stage-host-ack.json"); check(!ack.exists() && !Files.isSymbolicLink(ack.toPath()))
        val marker = JSONObject().put("caseRun", run).put("productSource", source).put("apkSHA256", apkSHA)
            .put("stage", stage).put("elapsedMs", SystemClock.elapsedRealtime() - started)
            .put("fixtureSHA256", fixtureSHA).put("inputAttempt", inputAttempt).put("jobID", jobID).put("resultSHA256", resultSHA)
            .put("delivery", run).put("sharedDisplayName", fixtureName)
            .put("donorAPK_SHA256", donorCandidateSHA).put("intentAction",Intent.ACTION_VIEW).put("resolvedReceiverComponent",resolvedComponent).put("resolverSelectionTaken",resolverSelected)
            .put("exportConfirmationTaken", false).put("viewerLaunchClaim", false).put("visualReviewClaim", false)
        val bytes = marker.toString().toByteArray(Charsets.UTF_8); val markerSHA = hash(bytes)
        val path = File(evidence, "$stage-observed.json"); val temp = File(evidence, "$stage-observed.pending")
        check(!path.exists() && temp.createNewFile()); temp.writeBytes(bytes); check(temp.renameTo(path))
        Log.i("Phase2ViewV1", "PHASE2_ANDROID_VIEW_V1_OBSERVED ${marker}")
        await("Fresh immutable-source host checkpoint $stage", 30000) {
            if (beforeStart) assertEquals("No admission while awaiting host ACK", priorJobs.keys, jobs().keys)
            if (!ack.exists()) false else {
                val a = json(ack)
                assertEquals(setOf("caseRun", "productSource", "apkSHA256", "stage", "markerSHA256", "hostAuditPassed", "priorReceiverProtectedPreserved", "donorPriorFilesPreservedAndOnlyGrantEventsAppended", "actualCrossUIDReadGrantVerified", "oldJobsResultsInputsExportsQueueUnchanged", "typedStageAdditionsVerified", "cacheChangesRecognizedOnly"), keys(a))
                assertEquals(run, a.getString("caseRun")); assertEquals(source, a.getString("productSource"))
                assertEquals(apkSHA, a.getString("apkSHA256")); assertEquals(stage, a.getString("stage")); assertEquals(markerSHA, a.getString("markerSHA256"))
                for (key in listOf("hostAuditPassed", "priorReceiverProtectedPreserved", "donorPriorFilesPreservedAndOnlyGrantEventsAppended", "actualCrossUIDReadGrantVerified", "oldJobsResultsInputsExportsQueueUnchanged", "typedStageAdditionsVerified", "cacheChangesRecognizedOnly")) assertTrue(flag(a, key))
                true
            }
        }
    }

    @Test fun currentRealOpenWithViewReviewedFilenameExplicitStartResultAndDoneEquivalentToLibrary() {
        receiveActualView(); reviewedSetup(); verifyNewResult()
        await("Actual completed processing UI") { ownForeground(); has("Conversion complete") && actions("View result").size == 1 }
        action("View result").click(); await("Current verified Result") { ownForeground(); has("Your video is ready.") }
        action("Open video") // Presence only: never launch platform viewer.
        capture("new-current-shared-result"); checkpoint("committedResult")
        // Android MaterialPageRoute has no literal Done. This existing action
        // calls the identical guarded ResultView._done / LibraryReturnScope.
        action("Convert another file").click(); library(); capture("done-equivalent-selected-library")
        verifyNewResult(); assertEquals(providerOpensBefore, owned("input-provider-opens.txt").readText())
        assertEquals("1", owned("input-provider-cancellations.txt").readText()); checkpoint("doneReturnedLibrary")
    }
}
