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

/** Bounded two-grant explicit queue journey. No export, edit,
 * reseed, install or restore. AddQueue and QueueStart each require their own host ACK. Host independently owns preservation.
 * Stale-node retries wrap reads only; all taps/back/scroll are single actions.
 * Every run requires the separately frozen host baseline and explicit permit. */
@RunWith(AndroidJUnit4::class)
class Phase2CurrentMultipleShareConversionUiTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context get() = instrumentation.targetContext
    private val device = UiDevice.getInstance(instrumentation)
    private val source = "3fbec00fec62d0204f0f3bd94b4b97a05ffce415"
    private val apkSHA = "682bbb10d521a058bc2b8737c39837af84cee8b1cca71c45cea67936c042779e"
    private val compileSHA = "320f98d7b7c61747334ac49d52c955dab4b03c46c15ea7fb0122c18107c1c3f3"
    private val donorCandidateSHA = "bba20d1c15175569e1ec0f265d3040e9126314d9c011bbdbdd143ec82cb4f9d0" // Actual root donor007 compile; not a runtime qualification.
    private val runtimeReleased = true // Root-reviewed UI sequence; host release and fresh case permit remain mandatory.
    private val fixtureSHA = MultipleShareConversionContract.fixtureSHA
    private val fixtureBytes = MultipleShareConversionContract.fixtureBytes
    private val stages = MultipleShareConversionContract.stages
    private val resolverLabel = "ClipSail Dev"
    private val resolvedComponent = "com.example.video_converter/com.example.video_converter.MainActivity"
    private lateinit var evidence: File
    private lateinit var run: String
    private lateinit var donorPrefixSHA: String
    private var donorPrefixBytes = 0L
    private var resolverSelected = false
    private var started = 0L
    private var stageIndex = 0
    private var caseWall=Instant.EPOCH
    private var priorJobs = emptyMap<String, String>()
    private var priorInputs = emptySet<String>()
    private var priorDomain = emptyMap<String, String>()
    private var priorDomainMetadata = emptyMap<String, String>()
    private var priorInputFiles = emptySet<String>()
    private var receipts = JSONArray()
    private var latestRows = JSONArray()
    private var addCount=0
    private var startCount=0
    private var doneCount=0
    private var admittedQueueRevision:Long?=null
    private var priorQueueRevision:Long?=null
    private var initialQueueSHA=""
    private var initialPolicySHA=""
    private var initialPolicy:JSONObject?=null
    private var admittedMembers=JSONArray()
    private var admittedCreated=emptyMap<String,String>()
    private var libraryRows=JSONArray()
    private var members=JSONArray()
    private var queueSnapshot:Any=JSONObject.NULL
    private var selectedResultID=""
    private var resultHeroID=""
    private var librarySelected=false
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
        while (SystemClock.elapsedRealtime() < until) { check(started==0L || SystemClock.elapsedRealtime()-started<600000L) { "Bounded ten-minute native case deadline" }; if (SharingV3Observation.read { condition() }) return; SystemClock.sleep(100) }
        capture("timeout"); throw AssertionError(label)
    }
    private fun capture(name: String) {
        if (!::evidence.isInitialized) return
        device.dumpWindowHierarchy(File(evidence, "$name.xml")); check(device.takeScreenshot(File(evidence, "$name.png")))
    }
    private fun assertPriorJobs() {
        val current=jobHashes()
        for((id,digest) in priorJobs) assertEquals("Prior job changed: $id",digest,current[id])
        val added=current.keys-priorJobs.keys
        check(added.size <= (if(addCount==0) 0 else 2))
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

    private fun domainHashes(content: Boolean = true): Map<String, String> {
        val result = sortedMapOf<String, String>()
        for (name in listOf("jobs", "results", "exports", "export-attempts", "queue")) {
            val root = owned(name)
            if (!root.exists()) continue
            root.walkTopDown().forEach { file ->
                check(!Files.isSymbolicLink(file.toPath()))
                if (file.isFile) result[file.relativeTo(context.filesDir.canonicalFile).path] = if (content) hash(file) else "${file.length()}:${file.lastModified()}"
                else check(file.isDirectory)
            }
        }
        return result
    }
    private fun preserveBoundary(full:Boolean=false) {
        assertPriorJobs()
        val current=domainHashes(content=false)
        for((path,value) in priorDomainMetadata) if(!(addCount==1 && path=="queue/queue.json")) assertEquals("Prior domain metadata changed: $path",value,current[path])
        if(full) {
            val currentBytes=domainHashes()
            for((path,value) in priorDomain) if(!(addCount==1 && path=="queue/queue.json")) assertEquals("Prior domain bytes changed: $path",value,currentBytes[path])
        }
        if(addCount==0) {
            assertEquals(priorDomainMetadata.keys,current.keys)
            if(full) assertEquals(priorDomain,domainHashes())
        }
    }
    private fun inputFiles(): Set<String> = listOf("inputs", "input-attempts", "input-retention").flatMap { name ->
        val root = owned(name)
        if (!root.exists()) emptyList() else root.walkTopDown().filter { file ->
            check(!Files.isSymbolicLink(file.toPath())); file.isFile
        }.map { it.relativeTo(context.filesDir.canonicalFile).path }.toList()
    }.toSet()
    private fun inputBoundary(beforeImport: Boolean) {
        assertTrue(inputFiles().containsAll(priorInputFiles))
        val added = inputFiles() - priorInputFiles
        if (beforeImport) { assertEquals(priorInputs, inputs()); assertTrue(added.isEmpty()) }
        else {
            val expected = (0 until receipts.length()).flatMap { index ->
                val attempt = receipts.getJSONObject(index).getString("attempt")
                listOf("inputs/import-$attempt/input.json", "inputs/import-$attempt/source.media", "input-attempts/$attempt.json", "input-retention/$attempt.json")
            }.toSet()
            assertEquals("Exactly eight staged input files; no silent extra attempt", expected, added)
        }
    }
    /** Resolve an exact label to its own clickable ancestor, never coordinates. */
    private fun clickable(label: String): List<UiObject2> = SharingV3Observation.read {
        val exactLabels = if (label.contains('\n')) (labels(label) + labels(label.replace("\n", "\\n"))) else labels(label)
        exactLabels.distinctBy { it.visibleBounds.toShortString() }.mapNotNull { child ->
            var row: UiObject2? = child
            while (row != null && !row!!.isClickable) row = row!!.parent
            row?.takeIf { it.isEnabled && it.visibleBounds.height() >= 40 && it.visibleBounds.width() > 0 && it.visibleBounds.contains(child.visibleBounds) }
        }.distinctBy { it.visibleBounds.toShortString() }
    }
    private fun stable(label: String, scroll: Boolean = false): UiObject2 {
        ownForeground()
        if (scroll) {
            var found = clickable(label).isNotEmpty()
            for (direction in listOf(Direction.DOWN, Direction.UP)) {
                repeat(12) {
                    if (!found) {
                        val scrolls = device.findObjects(By.pkg(context.packageName).scrollable(true)); check(scrolls.size <= 1)
                        if (scrolls.size == 1) scrolls.single().scroll(direction, .3f)
                        device.waitForIdle(300); ownForeground(); found = clickable(label).isNotEmpty()
                    }
                }
                if (found) break
            }
        }
        var previous: android.graphics.Rect? = null
        var since = 0L
        var settled: android.graphics.Rect? = null
        await("Unique enabled exact action stable 400ms: $label", 15000) {
            ownForeground(); preserveBoundary()
            val rows = clickable(label); check(rows.size <= 1)
            val rect = rows.singleOrNull()?.visibleBounds
            if (rect == null || rect.left < 0 || rect.right > device.displayWidth || rect.top < 0 || rect.bottom > device.displayHeight) { previous = null; since = 0; false }
            else {
                val now = SystemClock.elapsedRealtime()
                if (previous != rect) { previous = android.graphics.Rect(rect); since = now; false }
                else if (now - since >= 400) { settled = android.graphics.Rect(rect); true } else false
            }
        }
        capture("before-action-${stageIndex}-${label.hashCode()}")
        val rows = clickable(label); assertEquals(1, rows.size); assertEquals(settled, rows.single().visibleBounds)
        return rows.single()
    }
    private fun measuredExact(label: String) {
        for (direction in listOf(Direction.DOWN, Direction.UP)) repeat(12) {
            ownForeground(); preserveBoundary()
            if (has(label)) return
            val scrolls = device.findObjects(By.pkg(context.packageName).scrollable(true)); check(scrolls.size <= 1)
            if (scrolls.size == 1) scrolls.single().scroll(direction, .3f)
            device.waitForIdle(300)
        }
        capture("missing-exact-fact"); error("Exact source-derived fact missing: $label")
    }

    @Before fun launch() {
        // Intentionally disabled source preparation: no device query, evidence
        // directory or fixture delivery before a separately reviewed release.
        check(runtimeReleased) { "Source-only SEND_MULTIPLE observer; runtime release not granted" }
        require(hex(donorCandidateSHA, 64))
        val args = InstrumentationRegistry.getArguments()
        assertEquals("current-source-two-file-send-multiple-explicit-queue-start-v1", args.getString("phase2MultipleConversionPermit"))
        assertEquals("emulator-5592", args.getString("phase2MultipleConversionSerial"))
        assertEquals("video_converter_phase0_16kb", device.executeShellCommand("getprop ro.boot.qemu.avd_name").trim())
        assertEquals("1", device.executeShellCommand("getprop ro.kernel.qemu").trim())
        assertEquals("16384", device.executeShellCommand("getconf PAGE_SIZE").trim())
        assertEquals("2000", device.executeShellCommand("id -u").trim())
        assertTrue(Build.VERSION.SDK_INT >= 33)
        assertEquals("com.example.video_converter", context.packageName)
        assertTrue(context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0)
        assertEquals(apkSHA, hash(File(context.applicationInfo.sourceDir)))
        // App package visibility does not authorize querying the donor before
        // interaction. Read the owned installed package through shell2000,
        // which the host independently verifies; never change app queries.
        val paths = device.executeShellCommand("pm path dev.clipsail.senddonor").trim().lines()
        check(paths.size == 1 && paths.single().matches(Regex("package:/data/app/[A-Za-z0-9_./+=~-]+/base\\.apk")))
        val donorAPKPath = paths.single().removePrefix("package:")
        // UiAutomation tokenizes directly; literal shell quotes become filename bytes.
        // The pm path above is already restricted to one no-whitespace APK path.
        val donorHash = device.executeShellCommand("sha256sum $donorAPKPath").trim().split(Regex("\\s+"))
        check(donorHash.size == 2); assertEquals(donorCandidateSHA, donorHash[0]); assertEquals(donorAPKPath, donorHash[1])
        val donorPackages = device.executeShellCommand("pm list packages -U dev.clipsail.senddonor").trim().lines().filter { it.startsWith("package:dev.clipsail.senddonor uid:") }
        check(donorPackages.size == 1)
        val donorPackage = donorPackages.single()
        val donorUID = checkNotNull(Regex("package:dev\\.clipsail\\.senddonor uid:([0-9]+)").matchEntire(donorPackage)).groupValues[1].toInt()
        run = checkNotNull(args.getString("phase2MultipleConversionCaseRun")); require(hex(run, 32))
        val raw = checkNotNull(args.getString("phase2MultipleConversionBinding")); require(raw.toByteArray(Charsets.UTF_8).size <= 16384)
        val b = JSONObject(raw)
        assertEquals(setOf("caseRun", "productSource", "apkSHA256", "compileBindingSHA256", "fixtureSHA256", "donorAPK_SHA256", "receiverBaselineManifestSHA256", "donorBaselineManifestSHA256", "receiverPriorFileCount", "donorPriorFileCount", "donorEventsPrefixSHA256", "donorEventsPrefixBytes", "receiverUID", "donorUID", "preflightPassed", "receiverAppLabel", "inboundAction", "resolvedReceiverComponent", "priorQueueSHA256", "priorReviewPolicySHA256", "predictedReviewIneligible"), keys(b))
        for ((key, expected) in mapOf("caseRun" to run, "productSource" to source, "apkSHA256" to apkSHA, "compileBindingSHA256" to compileSHA, "fixtureSHA256" to fixtureSHA, "donorAPK_SHA256" to donorCandidateSHA, "receiverAppLabel" to resolverLabel, "inboundAction" to Intent.ACTION_SEND_MULTIPLE, "resolvedReceiverComponent" to resolvedComponent)) assertEquals(expected, b.getString(key))
        assertTrue(flag(b, "preflightPassed"))
        for (key in listOf("receiverBaselineManifestSHA256", "donorBaselineManifestSHA256", "donorEventsPrefixSHA256")) require(hex(b.getString(key), 64))
        for (key in listOf("receiverPriorFileCount", "donorPriorFileCount", "donorEventsPrefixBytes", "receiverUID", "donorUID")) require(b.opt(key) is Int || b.opt(key) is Long)
        require(b.getLong("receiverPriorFileCount") > 0 && b.getLong("donorPriorFileCount") > 0)
        donorPrefixSHA = b.getString("donorEventsPrefixSHA256"); donorPrefixBytes = b.getLong("donorEventsPrefixBytes")
        require(donorPrefixBytes in 1299L..60000L)
        assertEquals(android.os.Process.myUid(), b.getInt("receiverUID")); assertEquals(donorUID, b.getInt("donorUID")); assertNotEquals(b.getInt("receiverUID"), b.getInt("donorUID"))
        check(flag(b,"predictedReviewIneligible"))
        val queueFile=owned("queue/queue.json")
        initialQueueSHA=if(queueFile.exists()) hash(queueFile) else ""
        assertEquals(initialQueueSHA,b.getString("priorQueueSHA256"))
        if(queueFile.exists()) {
            val q=json(queueFile);priorQueueRevision=q.getLong("revision")
            check((0 until q.getJSONArray("members").length()).none { q.getJSONArray("members").getJSONObject(it).getString("state") in setOf("waiting","running","interrupted") })
        }
        val policyFile=owned("review-policy-v1.json")
        initialPolicySHA=if(policyFile.exists()) hash(policyFile) else ""
        assertEquals(initialPolicySHA,b.getString("priorReviewPolicySHA256"))
        initialPolicy=if(policyFile.exists()) json(policyFile) else null
        checkReviewIneligible(initialPolicy)
        assertTrue(jobs().values.none { it.getString("state") in setOf("inspecting", "processing", "validating") })
        priorJobs = jobHashes(); priorInputs = inputs(); priorInputFiles = inputFiles(); priorDomain = domainHashes(); priorDomainMetadata = domainHashes(content = false)
        val external = checkNotNull(context.getExternalFilesDir(null)).canonicalFile
        check(external.isDirectory && !Files.isSymbolicLink(external.toPath()))
        val parent = File(external, "phase2-android-send-multiple-conversion")
        check(!Files.isSymbolicLink(parent.toPath()) && parent.canonicalFile == parent.absoluteFile)
        val fresh = File(parent, run); check(!fresh.exists() && fresh.mkdirs()); check(fresh.canonicalFile == fresh.absoluteFile)
        evidence = fresh
        started = SystemClock.elapsedRealtime();caseWall=Instant.now()
        context.startActivity(context.packageManager.getLaunchIntentForPackage(context.packageName)!!.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK))
        assertTrue(device.wait(Until.hasObject(By.pkg(context.packageName)), 30000))
        library(); capture("initial-loaded-library")
        // Do not change layout or generate thumbnails. Initial controls must
        // prove the already selected List mode, before they scroll offscreen.
        // The single layout toggle is labeled with the layout it switches to, so the
        // active List layout shows exactly one "Grid view" button and no "List view".
        assertEquals(0, labels("List view").size)
        assertEquals(1, labels("Grid view").size)
        preserveBoundary()
    }
    @After fun retain() {
        if (!::evidence.isInitialized) return
        capture("final"); preserveBoundary(full = true)
        if (receipts.length() == 2) assertEquals(receipts.toString(), copiedReceipts().toString())
        // Host always retains backups and independently restores all four APKs.
        // No cleanup, provider call, import cancellation or deletion here.
    }

    private fun actualDelivery() {
        context.startActivity(Intent().setComponent(android.content.ComponentName("dev.clipsail.senddonor", "dev.clipsail.senddonor.MultipleShareActivity"))
            .putExtra("delivery", run).putExtra("eventsPrefixBytes", donorPrefixBytes).putExtra("eventsPrefixSHA256", donorPrefixSHA).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        assertTrue(device.wait(Until.hasObject(By.pkg("dev.clipsail.senddonor")), 15000))
        val donorButton = "Share 2 generated clips with ClipSail"
        var prior: android.graphics.Rect? = null; var since = 0L
        await("Exact donor button stable 400ms", 15000) {
            check(device.currentPackageName == "dev.clipsail.senddonor")
            val rows = device.findObjects(By.pkg("dev.clipsail.senddonor").desc(donorButton)).filter { it.isEnabled && it.isClickable && it.visibleBounds.height() >= 40 }
            check(rows.size <= 1)
            val rect = rows.singleOrNull()?.visibleBounds
            if (rect == null) false else {
                val now = SystemClock.elapsedRealtime()
                if (rect != prior) { prior = android.graphics.Rect(rect); since = now; false } else now - since >= 400
            }
        }
        capture("before-real-donor-share")
        val donorRows = device.findObjects(By.pkg("dev.clipsail.senddonor").desc(donorButton)).filter { it.isEnabled && it.isClickable }
        assertEquals(1, donorRows.size); assertEquals(prior, donorRows.single().visibleBounds); donorRows.single().click()
        val until = SystemClock.elapsedRealtime() + 15000
        var target: UiObject2? = null; prior = null; since = 0L
        while (SystemClock.elapsedRealtime() < until && device.currentPackageName != context.packageName) {
            val foreground = device.currentPackageName
            check(foreground in setOf("dev.clipsail.senddonor", "android", "com.android.intentresolver")) { "Unrelated multiple-share foreground" }
            if (foreground != "dev.clipsail.senddonor") {
                val candidate = SharingV3Observation.read {
                    val found = (device.findObjects(By.pkg(foreground).text(resolverLabel)) + device.findObjects(By.pkg(foreground).desc(resolverLabel))).distinctBy { it.visibleBounds.toShortString() }
                    check(found.size <= 1)
                    found.singleOrNull()?.let { label ->
                        var row: UiObject2? = label
                        while (row != null && !row!!.isClickable) row = row!!.parent
                        row?.takeIf { it.isEnabled && it.visibleBounds.height() >= 40 && it.visibleBounds.contains(label.visibleBounds) }?.let { it to android.graphics.Rect(it.visibleBounds) }
                    }
                }
                val now = SystemClock.elapsedRealtime()
                if (candidate == null) { prior = null; since = now }
                else if (prior != candidate.second) { prior = candidate.second; since = now }
                else if (now - since >= 400) { target = candidate.first; break }
            }
            SystemClock.sleep(100)
        }
        if (target != null) {
            capture("before-resolver-selection")
            val foreground=device.currentPackageName;check(foreground in setOf("android","com.android.intentresolver"))
            val fresh=SharingV3Observation.read {
                val found=(device.findObjects(By.pkg(foreground).text(resolverLabel))+device.findObjects(By.pkg(foreground).desc(resolverLabel))).distinctBy { it.visibleBounds.toShortString() }
                check(found.size==1);val label=found.single();var row:UiObject2?=label
                while(row!=null && !row!!.isClickable) row=row!!.parent
                val action=checkNotNull(row);check(action.isEnabled && action.visibleBounds==prior && action.visibleBounds.contains(label.visibleBounds));action
            }
            fresh.click();resolverSelected=true
        }
        // The sole actual OS match may open directly; report false in that path.
        await("Two-item arrival without copy") { device.currentPackageName == context.packageName && has("2 shared files. Choose files to review.") && clickable("Choose file").size == 1 }
        capture("multiple-arrival"); checkpoint(stages[0])
        stable("Choose file").click()
        await("Pro multi-import choice, before import") { ownForeground(); has("Review shared files") && clickable("Import all 2 shared files").size == 1 }
        capture("multiple-choice"); checkpoint(stages[1])
        stable("Import all 2 shared files").click() // Exactly one explicit acquisition gesture.
    }

    private fun copiedReceipts(): JSONArray {
        val added = inputs() - priorInputs; check(added.size == 2)
        val values = added.map { directory ->
            val attempt = directory.removePrefix("import-")
            check(attempt.matches(Regex("[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}")))
            val receiptFile = owned("inputs/$directory/input.json"); val r = json(receiptFile)
            check(keys(r) == setOf("schemaVersion", "attempt", "kind", "file", "bytes", "sha256", "displayName"))
            check(r.opt("schemaVersion") is Int && r.getInt("schemaVersion") == 1 && r.getString("attempt") == attempt)
            check(r.getString("kind") == "files" && r.getString("file") == "source.media")
            check((r.opt("bytes") is Int || r.opt("bytes") is Long) && r.getLong("bytes") == fixtureBytes && r.getString("sha256") == fixtureSHA)
            val media = owned("inputs/$directory/source.media"); check(media.length() == fixtureBytes && hash(media) == fixtureSHA)
            val journalFile = owned("input-attempts/$attempt.json"); val j = json(journalFile)
            check(keys(j) == setOf("schemaVersion", "attempt", "kind", "phase", "error"))
            check(j.opt("schemaVersion") is Int && j.getInt("schemaVersion") == 1 && j.getString("attempt") == attempt && j.getString("kind") == "files" && j.getString("phase") == "staged" && j.isNull("error"))
            val ledgerFile = owned("input-retention/$attempt.json"); val l = json(ledgerFile)
            check(keys(l) == setOf("schemaVersion", "attempt", "bytes", "sha256", "startedAt", "expiresAt", "expired"))
            check(l.opt("schemaVersion") is Int && l.getInt("schemaVersion") == 1 && l.getString("attempt") == attempt && l.getString("sha256") == fixtureSHA)
            check((l.opt("bytes") is Int || l.opt("bytes") is Long) && l.getLong("bytes") == fixtureBytes && l.opt("expired") is Boolean && !l.getBoolean("expired"))
            check(Duration.between(Instant.parse(l.getString("startedAt")), Instant.parse(l.getString("expiresAt"))) == Duration.ofDays(7))
            JSONObject().put("attempt", attempt).put("displayName", r.getString("displayName")).put("bytes", fixtureBytes).put("sha256", fixtureSHA)
                .put("receiptSHA256", hash(receiptFile)).put("journalSHA256", hash(journalFile)).put("ledgerSHA256", hash(ledgerFile))
        }
        check(values.map { it.getString("displayName") }.toSet() == MultipleShareConversionContract.names.toSet())
        val result = JSONArray()
        for ((index, name) in MultipleShareConversionContract.names.withIndex()) result.put(values.single { it.getString("displayName") == name }.put("index", index))
        MultipleShareConversionContract.validateVector(stages[2], result)
        return result
    }
    private fun verifiedCopiesReady(): Boolean {
        val added = inputs() - priorInputs; check(added.size <= 2)
        if (added.size != 2) return false
        // Pending publication is not a malformed committed receipt. Wait only
        // for absent receipt/journal/ledger or a real nonterminal journal.
        for (directory in added) {
            val attempt = directory.removePrefix("import-")
            val r = owned("inputs/$directory/input.json"); val j = owned("input-attempts/$attempt.json"); val l = owned("input-retention/$attempt.json")
            if (!r.exists() || !j.exists() || !l.exists()) return false
            if (json(j).getString("phase") != "staged") return false
        }
        receipts = copiedReceipts(); return true
    }
    /** Current ListTiles have exact name+summary, distinct from the first
     * SourceSummaryCard whose caption also includes 240p. No bare-name match. */
    private fun selectedRow(name: String): Pair<String, android.graphics.Rect>? = SharingV3Observation.read {
        val facts = "111.4 KB · 00:03 · Video"
        val exact = "$name\n$facts"
        val merged = (labels(exact) + labels(exact.replace("\n", "\\n"))).distinctBy { it.visibleBounds.toShortString() }
        check(merged.size <= 1)
        if (merged.size == 1) return@read (merged.single().contentDescription ?: merged.single().text ?: error("Missing exact selected label")) to android.graphics.Rect(merged.single().visibleBounds)
        // Source ListTile contains exactly these Text children. A split shape
        // must be one aligned adjacent pair; the source card's 240p facts do
        // not match, and a bare matching filename never suffices.
        val pairs = labels(name).flatMap { title -> labels(facts).mapNotNull { detail ->
            val n = title.visibleBounds; val f = detail.visibleBounds
            if (n.left == f.left && n.bottom <= f.top && f.top - n.bottom <= 8 && n.width() > 0 && f.width() > 0)
                exact to android.graphics.Rect(n).apply { union(f) } else null
        } }
        check(pairs.size <= 1)
        pairs.singleOrNull()
    }
    private fun selectionRows() {
        // Back retains SourcePage's scroll position. Locate both real selection
        // rows with current-route scrolling, without altering the selection.
        var visible: List<Pair<String, android.graphics.Rect>>? = null
        for (direction in listOf(Direction.DOWN, Direction.UP)) {
            repeat(12) {
                if (visible == null) {
                    ownForeground(); preserveBoundary()
                    val rows = MultipleShareConversionContract.names.map { selectedRow(it) }
                    if (rows.all { it != null && it.second.height() >= 40 && it.second.width() > device.displayWidth * .4 } &&
                        rows[0]!!.second.bottom <= rows[1]!!.second.top) visible = rows.filterNotNull()
                    else {
                        val scrolls = device.findObjects(By.pkg(context.packageName).scrollable(true)); check(scrolls.size <= 1)
                        if (scrolls.size == 1) scrolls.single().scroll(direction, .25f)
                        device.waitForIdle(300)
                    }
                }
            }
            if (visible != null) break
        }
        val found = checkNotNull(visible) { "Exact two ordered selected-source rows unavailable" }
        latestRows = JSONArray()
        for ((index, row) in found.withIndex()) latestRows.put(JSONObject().put("index", index).put("label", row.first).put("bounds", row.second.toShortString()))
        capture("selected-source-rows-$stageIndex")
    }
    private fun batchRows() {
        measuredExact("Review batch")
        val rows = JSONArray()
        for ((index, name) in MultipleShareConversionContract.names.withIndex()) {
            val exact = "$name\nReady · about 821.9 KB"
            // Scroll to each complete checkbox row without toggling it.
            var found: List<UiObject2> = emptyList()
            for (direction in listOf(Direction.DOWN, Direction.UP)) {
                repeat(12) {
                    if (found.isEmpty()) {
                        found = SharingV3Observation.read { (labels(exact) + labels(exact.replace("\n", "\\n"))).distinctBy { it.visibleBounds.toShortString() }.filter { it.isEnabled && it.isCheckable && it.isChecked && it.visibleBounds.height() >= 40 } }
                        if (found.isEmpty()) {
                            val scrolls = device.findObjects(By.pkg(context.packageName).scrollable(true)); check(scrolls.size <= 1)
                            if (scrolls.size == 1) scrolls.single().scroll(direction, .3f)
                            device.waitForIdle(300); ownForeground(); preserveBoundary()
                        }
                    }
                }
                if (found.isNotEmpty()) break
            }
            check(found.size == 1) { "Exact selected ready batch checkbox missing: $index" }
            rows.put(JSONObject().put("index", index).put("label", found.single().contentDescription ?: found.single().text).put("bounds", found.single().visibleBounds.toShortString()).put("checked", true))
            capture("ready-batch-member-$index")
        }
        latestRows = rows
        // Presence-only observation of the actual enabled admission control.
        // It is deliberately never clicked, nor is Queue Start.
        stable("Add 2 to queue", scroll = true)
        capture("batch-review-before-admission")
        val expectedSummary = "2 selected · estimated results 1.6 MB"
        val expectedSpace = "Allow about 21.3 MB of private space for retained results, temporary work and safety headroom."
        // Flutter may merge adjacent static Text siblings. Match complete exact
        // source sentences, not a substring or estimated-space guess.
        val all = SharingV3Observation.read { device.findObjects(By.pkg(context.packageName)).mapNotNull { it.contentDescription?.takeIf { value -> value.isNotBlank() } ?: it.text }.toSet() }
        val capacity = Regex("[0-9]+(?:\\.[0-9]+)? (?:bytes|KB|MB) available when review opened\\. Space is checked again before admission and each encode\\.")
        val combined = all.filter { label ->
            val lines = label.replace("\\n", "\n").split('\n')
            lines.size == 3 && lines[0] == expectedSummary && lines[1] == expectedSpace && capacity.matches(lines[2])
        }
        val split = has(expectedSummary) && has(expectedSpace) && all.count { capacity.matches(it) } == 1
        check(combined.size == 1 || split) { "Exact aggregate estimate/required space/capacity semantics missing" }
    }
    private fun checkReviewIneligible(policy:JSONObject?,additional:Boolean=true) {
        if(policy==null) return
        check(keys(policy)==setOf("version","completions","first","last","attempts"))
        check(policy.opt("version") is Int && policy.getInt("version")==1)
        val ids=policy.getJSONArray("completions");check(ids.length()<=3)
        val names=(0 until ids.length()).map { ids.getString(it) };check(names.toSet().size==names.size)
        check(policy.opt("attempts") is Int && policy.getInt("attempts") in 0..3)
        check((ids.length()==0)==policy.isNull("first"));check((policy.getInt("attempts")==0)==policy.isNull("last"))
        if(ids.length()==0) return
        val now=Instant.now();val first=Instant.parse(policy.getString("first"))
        val last=if(policy.isNull("last")) null else Instant.parse(policy.getString("last"))
        check(last==null || !last.isBefore(first))
        val eligibleAfterCompletion=ids.length()+(if(additional) 1 else 0)>=3 && !now.plusSeconds(600).isBefore(first.plus(Duration.ofDays(7))) &&
            policy.getInt("attempts")<3 && (last==null || !now.plusSeconds(600).isBefore(last.plus(Duration.ofDays(120))))
        check(!eligibleAfterCompletion) { "Bounded case must not trigger an optional store flow" }
    }
    private fun policyCompleted():Boolean {
        val file=owned("review-policy-v1.json")
        if(!file.exists() || owned("review-policy-v1.json.pending").exists()) return false
        val value=json(file);check(keys(value)==setOf("version","completions","first","last","attempts"))
        val expected=initialPolicy?.getJSONArray("completions") ?: JSONArray()
        val ids=(0 until expected.length()).map { expected.getString(it) }.toMutableList()
        check(selectedResultID !in ids);ids.add(selectedResultID);if(ids.size>3) ids.removeAt(0)
        check(value.opt("version") is Int && value.getInt("version")==1)
        check((0 until value.getJSONArray("completions").length()).map { value.getJSONArray("completions").getString(it) }==ids)
        check(value.opt("attempts") is Int && value.getInt("attempts")== (initialPolicy?.getInt("attempts") ?: 0))
        if(initialPolicy==null || initialPolicy!!.isNull("first")) {
            val first=Instant.parse(value.getString("first"));check(!first.isBefore(caseWall.minusSeconds(5)) && !first.isAfter(Instant.now().plusSeconds(5)))
        } else check(value.getString("first")==initialPolicy!!.getString("first"))
        check(MultipleShareConversionContract.canonical(value.opt("last"))==MultipleShareConversionContract.canonical(initialPolicy?.opt("last")))
        checkReviewIneligible(value,additional=false)
        return true
    }
    private fun verifySnapshots(job:JSONObject,index:Int,batchID:String) {
        val s=job.getJSONObject("snapshots");check(keys(s)==setOf("version","batch","capability","entitlement"))
        check(s.opt("version") is Int && s.getInt("version")==1)
        val b=s.getJSONObject("batch");check(keys(b)==setOf("id","position","total"))
        check(b.getString("id")==batchID && b.opt("position") is Int && b.getInt("position")==index && b.opt("total") is Int && b.getInt("total")==2)
        val cap=s.getJSONObject("capability");check(keys(cap)==setOf("encoders","maxLongEdge","maxShortEdge","maxFrameRate"))
        for((key,limit) in mapOf("maxLongEdge" to 1920,"maxShortEdge" to 1080,"maxFrameRate" to 30)) check(cap.opt(key) is Int && cap.getInt(key)==limit)
        val encoders=cap.getJSONArray("encoders");val values=(0 until encoders.length()).map { encoders.getString(it) }
        check(values==values.distinct().sorted() && values.size in 2..100 && values.containsAll(listOf("h264_mediacodec","aac")))
        check(values.all { it in setOf("h264_mediacodec","h264_videotoolbox","aac","libmp3lame","pcm_s16le") })
        val ent=s.getJSONObject("entitlement");check(keys(ent)==setOf("evidence","admittedAt","expiresAt") && ent.getString("evidence")=="internalPreview" && ent.isNull("expiresAt"))
        val at=Instant.parse(ent.getString("admittedAt"));check(!at.isBefore(caseWall.minusSeconds(5)) && !at.isAfter(Instant.now().plusSeconds(5)))
    }
    private fun measuredArtifact(job:JSONObject):Pair<String,Long> {
        val id=job.getString("id");val relative=job.getString("resultPath")
        check(relative.matches(Regex("results/$id/result-[A-Za-z0-9]+/result\\.mp4")))
        val media=owned(relative);check(media.length() in 1L..4194304L && media.length()==job.getLong("resultBytes"))
        check(hash(media)==job.getString("resultSha256"))
        val receipt=File(media.parentFile,"artifact.json");val a=json(receipt)
        check(keys(a)==setOf("schemaVersion","request","sourceBytes","sourceSha256","file","bytes","sha256","actual","attempts","encoder","elapsedMs"))
        check(a.opt("schemaVersion") is Int && a.getInt("schemaVersion")==1)
        MultipleShareConversionContract.validateRequest(a.getJSONObject("request"))
        check(a.getLong("sourceBytes")==fixtureBytes && a.getString("sourceSha256")==fixtureSHA && a.getString("file")=="result.mp4")
        check(a.getLong("bytes")==media.length() && a.getString("sha256")==job.getString("resultSha256"))
        check(a.opt("attempts") is Int && a.getInt("attempts")==1 && a.getString("encoder")=="h264_mediacodec")
        check(a.getLong("elapsedMs")>=0 && a.getLong("elapsedMs")==job.getLong("elapsedMs"))
        check(MultipleShareConversionContract.canonical(a.getJSONObject("actual"))==MultipleShareConversionContract.canonical(job.getJSONObject("actual")))
        val actual=a.getJSONObject("actual");val streams=actual.getJSONArray("streams")
        val videos=(0 until streams.length()).map { streams.getJSONObject(it) }.filter { it.getString("codec_type")=="video" }
        val audio=(0 until streams.length()).map { streams.getJSONObject(it) }.filter { it.getString("codec_type")=="audio" }
        check(streams.length()==2 && videos.size==1 && audio.size==1)
        val v=videos.single();check(v.getString("codec_name")=="h264" && v.getInt("width")==320 && v.getInt("height")==240 && v.getString("avg_frame_rate").toDouble()==30.0)
        check(audio.single().getString("codec_name")=="aac" && kotlin.math.abs(actual.getJSONObject("format").getString("duration").toDouble()-3.0)<=.1)
        // Independent complete video+audio decode is HOST authority, not this read.
        return hash(receipt) to media.length()
    }
    private fun jobVector(done:Boolean):JSONArray {
        val all=jobs();val added=all.keys-priorJobs.keys;check(added.size==2)
        val qFile=owned("queue/queue.json");val q=json(qFile);val batch=q.getString("id")
        val qMembers=q.getJSONArray("members");check(qMembers.length()==2)
        val result=JSONArray()
        val jobKeys=setOf("schemaVersion","snapshots","id","createdAt","updatedAt","revision","request","inputPath","sourceBytes","sourceSha256","state","runCount","encodeAttempts","error","resultPath","resultBytes","resultSha256","actual","encoder","elapsedMs","exportState","exportAttemptId","exportDestination","exportKind","exportError","exportBytes","exportVerified","exportTarget","exportSystemConfirmed","exportCleanupPending")
        for(index in 0..1) {
            val id=qMembers.getJSONObject(index).getString("jobId");check(id in added)
            val job=checkNotNull(all[id]);check(keys(job)==jobKeys && job.opt("schemaVersion") is Int && job.getInt("schemaVersion")==2 && job.getString("id")==id)
            val attempt=receipts.getJSONObject(index).getString("attempt")
            check(job.getString("inputPath")=="inputs/import-$attempt/source.media" && job.getLong("sourceBytes")==fixtureBytes && job.getString("sourceSha256")==fixtureSHA)
            MultipleShareConversionContract.validateRequest(job.getJSONObject("request"));verifySnapshots(job,index,batch)
            val created=Instant.parse(job.getString("createdAt"));val updated=Instant.parse(job.getString("updatedAt"))
            check(!created.isBefore(caseWall.minusSeconds(5)) && !updated.isBefore(created) && !updated.isAfter(Instant.now().plusSeconds(5)))
            if(admittedCreated.isNotEmpty()) check(job.getString("createdAt")==admittedCreated[id])
            check(job.opt("revision") is Int && job.getInt("revision")>=0)
            check(job.getString("state")==(if(done) "completed" else "ready"))
            check(job.opt("runCount") is Int && job.getInt("runCount")==(if(done) 1 else 0))
            check(job.opt("encodeAttempts") is Int && job.getInt("encodeAttempts")==(if(done) 1 else 0))
            check(job.isNull("error") && job.getString("exportState")=="none" && job.getString("exportTarget")=="files")
            for(key in listOf("exportAttemptId","exportDestination","exportKind","exportError","exportBytes")) check(job.has(key) && job.isNull(key))
            for(key in listOf("exportVerified","exportSystemConfirmed","exportCleanupPending")) check(job.opt(key) is Boolean && !job.getBoolean(key))
            val row=JSONObject().put("index",index).put("inputAttempt",attempt).put("jobID",id).put("jobRecordSHA256",hash(owned("jobs/$id.json")))
                .put("requestSHA256",hash(MultipleShareConversionContract.canonical(job.getJSONObject("request")).toByteArray(Charsets.UTF_8)))
                .put("snapshotsSHA256",hash(MultipleShareConversionContract.canonical(job.getJSONObject("snapshots")).toByteArray(Charsets.UTF_8)))
                .put("state",job.getString("state")).put("runCount",job.getInt("runCount")).put("encodeAttempts",job.getInt("encodeAttempts"))
            if(!done) {
                check(!owned("results/$id").exists())
                for(key in listOf("resultPath","resultBytes","resultSha256","actual","encoder","elapsedMs")) check(job.has(key) && job.isNull(key))
                for(key in listOf("resultPath","resultBytes","resultSHA256","artifactSHA256")) row.put(key,JSONObject.NULL)
            } else {
                check(job.getString("encoder")=="h264_mediacodec")
                val artifact=measuredArtifact(job)
                row.put("resultPath",job.getString("resultPath")).put("resultBytes",artifact.second).put("resultSHA256",job.getString("resultSha256")).put("artifactSHA256",artifact.first)
            }
            if(admittedMembers.length()==2) {
                val old=admittedMembers.getJSONObject(index)
                for(key in listOf("index","inputAttempt","jobID","requestSHA256","snapshotsSHA256")) check(row.get(key)==old.get(key))
            }
            result.put(row)
        }
        if(admittedQueueRevision==null) admittedQueueRevision=q.getLong("revision")
        queueSnapshot=JSONObject(q.toString()).put("sha256",hash(qFile))
        MultipleShareConversionContract.validateMembers(if(done) stages[5] else stages[4],result)
        MultipleShareConversionContract.validateQueue(if(done) stages[5] else stages[4],queueSnapshot,result,admittedQueueRevision)
        return result
    }
    private fun queueSummary(waiting:Boolean):Boolean {
        val counts=if(waiting) listOf("0 done","0 processing","2 waiting") else listOf("2 done","0 processing","0 waiting")
        val message="2 reviewed files are queued. Tap Start to begin."
        val block=counts.joinToString("\n")
        val exactBlocks=setOf(block,"Queue\n$block") + (if(waiting) setOf("$block\n$message","Queue\n$block\n$message") else emptySet())
        val labels=SharingV3Observation.read { device.findObjects(By.pkg(context.packageName)).mapNotNull { it.contentDescription?.takeIf { text -> text.isNotBlank() } ?: it.text }.map { it.replace("\\n","\n") }.toSet() }
        val summary=labels.any { it in exactBlocks } || counts.all { it in labels }
        val msg=!waiting || message in labels || labels.any { it=="$block\n$message" || it=="Queue\n$block\n$message" }
        return has("Batch queue") && summary && msg
    }
    private fun admitted() {
        await("Two ready jobs admitted, separate Start still untouched",30000) {
            ownForeground();preserveBoundary()
            check(startCount==0)
            val added=jobs().filterKeys { it !in priorJobs }
            check(added.size<=2)
            if(added.size<2 || !owned("queue/queue.json").exists() || !queueSummary(waiting=true)) false
            else {
                members=jobVector(false)
                check(admittedQueueRevision==(priorQueueRevision?.plus(1) ?: 0L))
                true
            }
        }
        admittedMembers=JSONArray(members.toString())
        admittedCreated=(0..1).associate { index -> val id=members.getJSONObject(index).getString("jobID");id to checkNotNull(jobs()[id]).getString("createdAt") }
        stable("Start queue",scroll=true)
        latestRows=JSONArray();capture("admitted-two-ready-before-separate-start");checkpoint(stages[4])
    }
    private fun completed() {
        await("Both exact new jobs committed after one Queue Start",120000) {
            ownForeground();preserveBoundary()
            val added=jobs().filterKeys { it !in priorJobs };check(added.keys== (0..1).map { admittedMembers.getJSONObject(it).getString("jobID") }.toSet())
            check(added.values.none { it.getString("state") in setOf("failed","canceled","interrupted","deleted") })
            if(added.values.any { it.getString("state")!="completed" }) false else {
                val q=json(owned("queue/queue.json"))
                if(!(0..1).all { q.getJSONArray("members").getJSONObject(it).getString("state")=="completed" }) false
                else { members=jobVector(true);true }
            }
        }
        await("Source-derived completed Queue summary",15000) { ownForeground();queueSummary(waiting=false) };capture("both-new-results-committed-before-view")
    }
    private fun sizeLabel(bytes:Long)=if(bytes<1000) "$bytes bytes" else if(bytes<1000000) String.format(java.util.Locale.US,"%.1f KB",bytes/1000.0) else String.format(java.util.Locale.US,"%.1f MB",bytes/1000000.0)
    /** Android merges the completed summary over the entire card, including its action. */
    private fun queueCard(index:Int):UiObject2? = SharingV3Observation.read {
        val name=MultipleShareConversionContract.names[index]
        val summary="$name\ncompleted\n${sizeLabel(members.getJSONObject(index).getLong("resultBytes"))} · Converted to MP4"
        // Actual Flutter Android AX uses content-desc, sometimes with literal
        // backslash-n delimiters. A bare filename cannot identify this card.
        val rows=device.findObjects(By.pkg(context.packageName).desc(summary)) +
            device.findObjects(By.pkg(context.packageName).desc(summary.replace("\n","\\n")))
        check(rows.size<=1) { "Ambiguous exact completed member summary" }
        rows.singleOrNull()
    }
    private data class QueueViewTarget(val action:UiObject2,val first:android.graphics.Rect,
        val second:android.graphics.Rect,val button:android.graphics.Rect)
    private fun viewFirstResult() {
        var previous:List<android.graphics.Rect>?=null;var since=0L
        var settled:List<android.graphics.Rect>?=null
        for(direction in listOf(Direction.DOWN,Direction.UP)) {
            var found=false
            repeat(12) {
                if(!found) {
                    ownForeground();preserveBoundary()
                    found=SharingV3Observation.read {
                        val first=queueCard(0)?.visibleBounds;val second=queueCard(1)?.visibleBounds
                        first!=null && second!=null && first.top<second.top && first.bottom<=second.top
                    }
                    if(!found) {
                        val scrolls=device.findObjects(By.pkg(context.packageName).scrollable(true));check(scrolls.size<=1)
                        if(scrolls.size==1) scrolls.single().scroll(direction,.25f)
                        device.waitForIdle(300)
                    }
                }
            }
            if(found) break
        }
        capture("queue-before-first-bound-view-lookup")
        fun target():QueueViewTarget? = SharingV3Observation.read {
            val firstCard=queueCard(0);val secondCard=queueCard(1)
            if(firstCard==null || secondCard==null) null else {
                val first=android.graphics.Rect(firstCard.visibleBounds)
                val second=android.graphics.Rect(secondCard.visibleBounds)
                check(first.width()>0 && first.height()>0 && second.width()>0 && second.height()>0)
                check(first.top<second.top && first.bottom<=second.top) { "Completed member cards overlap or reorder" }
                val rows=firstCard.findObjects(By.pkg(context.packageName).desc("View result"))
                    .filter { it.isEnabled && it.isClickable }
                check(rows.size<=1) { "Ambiguous member0 descendant View result" }
                rows.singleOrNull()?.let { action ->
                    val button=android.graphics.Rect(action.visibleBounds)
                    check(button.width()>0 && button.height()>=40 && first.contains(button))
                    check(!android.graphics.Rect.intersects(button,second))
                    check(button.left>=0 && button.top>=0 && button.right<=device.displayWidth && button.bottom<=device.displayHeight)
                    QueueViewTarget(action,first,second,button)
                }
            }
        }
        await("Member0 exact card descendant View result stable400ms",15000) {
            ownForeground();preserveBoundary();val row=target();val now=SystemClock.elapsedRealtime()
            val frames=row?.let { listOf(it.first,it.second,it.button) }
            if(frames==null) { previous=null;false } else if(previous!=frames) {
                previous=frames.map { android.graphics.Rect(it) };since=now;false
            } else if(now-since>=400) { settled=frames.map { android.graphics.Rect(it) };true } else false
        }
        capture("before-single-view-first-result")
        val row=SharingV3Observation.read {
            ownForeground();preserveBoundary();val fresh=checkNotNull(target())
            check(listOf(fresh.first,fresh.second,fresh.button)==settled)
            fresh
        }
        row.action.click() // Never retry an action inside the stale-read helper.
        selectedResultID=members.getJSONObject(0).getString("jobID");resultHeroID="result-preview-$selectedResultID"
        capture("result-before-bound-hero-lookup")
        await("Actual member0 Result hero identity",30000) {
            ownForeground();preserveBoundary()
            has("Your result") && device.findObjects(By.res(resultHeroID)).size==1 && clickable("Open video").size==1
        }
        latestRows=JSONArray();capture("both-output-host-proof-at-member0-result");checkpoint(stages[5])
    }
    private fun checkpoint(stage:String) {
        capture(stage);check(stageIndex<stages.size && stages[stageIndex]==stage)
        ownForeground();preserveBoundary(full=true);inputBoundary(stageIndex<2)
        MultipleShareConversionContract.validateTapBoundary(stage,addCount,startCount,doneCount,librarySelected)
        if(stageIndex>=2) assertEquals(receipts.toString(),copiedReceipts().toString())
        if(stageIndex>=4) members=jobVector(stageIndex>=5)
        MultipleShareConversionContract.validateVector(stage,receipts);MultipleShareConversionContract.validateMembers(stage,members)
        MultipleShareConversionContract.validateQueue(stage,queueSnapshot,members,admittedQueueRevision)
        val marker=JSONObject().put("caseRun",run).put("productSource",source).put("apkSHA256",apkSHA).put("compileBindingSHA256",compileSHA)
            .put("stage",stage).put("stageIndex",stageIndex).put("elapsedMs",SystemClock.elapsedRealtime()-started).put("fixtureSHA256",fixtureSHA)
            .put("delivery",run).put("donorAPK_SHA256",donorCandidateSHA).put("intentAction",Intent.ACTION_SEND_MULTIPLE).put("resolvedReceiverComponent",resolvedComponent)
            .put("resolverSelectionTaken",resolverSelected).put("inputReceipts",receipts).put("visibleRows",latestRows)
            .put("expectedDonorOpenIndices",if(stageIndex<2) JSONArray() else JSONArray().put(0).put(1)).put("expectedNewInputFiles",if(stageIndex<2) 0 else 8)
            .put("addToQueueTapCount",addCount).put("queueStartTapCount",startCount).put("doneEquivalentTapCount",doneCount)
            .put("queueSnapshot",queueSnapshot).put("queueRevisionAtAdmission",admittedQueueRevision ?: JSONObject.NULL).put("jobVector",members)
            .put("selectedResultJobID",selectedResultID).put("resultHeroIdentifier",resultHeroID).put("librarySelected",librarySelected).put("libraryRows",libraryRows)
            .put("doneActionLabel",if(doneCount==1) "Convert another file" else "").put("requiredHostResultDecodes",if(stageIndex>=5) 2 else 0)
            .put("exportConfirmationTaken",false)
        val bytes=marker.toString().toByteArray(Charsets.UTF_8);val markerSHA=hash(bytes)
        val path=File(evidence,"$stage-observed.json");val pending=File(evidence,"$stage-observed.pending");val ack=File(evidence,"$stage-host-ack.json")
        check(!path.exists() && !pending.exists() && !ack.exists() && !Files.isSymbolicLink(ack.toPath()))
        check(pending.createNewFile());pending.writeBytes(bytes);check(pending.renameTo(path))
        Log.i("Phase2MultipleConversionV1","PHASE2_ANDROID_SEND_MULTIPLE_CONVERSION_V1_OBSERVED $marker")
        await("Fresh full-conversion source/nonce/stage-bound host ACK: $stage",60000) {
            preserveBoundary();inputBoundary(stageIndex<2)
            if(!ack.exists()) false else {
                check(ack.length() in 1L..4096L)
                MultipleShareConversionContract.validateACK(json(ack),run,source,apkSHA,stage,markerSHA);true
            }
        }
        stageIndex++
    }
    @Test fun realTwoFileMultipleShareExplicitImportAdmissionSeparateStartBothResultsAndDoneEquivalent() {
        actualDelivery()
        await("Two verified private copies and source inspection") { ownForeground();preserveBoundary();has("Add media") && has("2 selected files") && verifiedCopiesReady() }
        capture("import-completed-before-source-assertions");selectionRows();checkpoint(stages[2])
        stable("Convert to MP4\n2 ready · 0 blocked · ≈ 1.6 MB for ready files",scroll=true).click()
        await("Actual checked BatchReview") { ownForeground();has("Review batch") }
        capture("batch-before-assertions");batchRows();checkpoint(stages[3])
        val add=stable("Add 2 to queue",scroll=true);check(addCount==0 && startCount==0);addCount=1;add.click()
        admitted()
        val start=stable("Start queue",scroll=true);check(addCount==1 && startCount==0);startCount=1;start.click()
        completed();viewFirstResult()
        val done=stable("Convert another file",scroll=true);check(doneCount==0);doneCount=1;done.click()
        resultHeroID="";library();librarySelected=true
        // Single layout toggle: active List layout offers only "Grid view".
        check(labels("List view").isEmpty())
        check(labels("Grid view").size==1)
        await("Both exact new completed identities visible in selected Library",15000) {
            ownForeground();preserveBoundary()
            val rows=JSONArray();var complete=true
            for(index in 0..1) {
                val id=members.getJSONObject(index).getString("jobID");val identifier="recent-job-$id"
                val found=SharingV3Observation.read { device.findObjects(By.res(identifier)).filter { it.visibleBounds.height()>0 && it.visibleBounds.width()>0 } }
                check(found.size<=1)
                if(found.size!=1) complete=false
                else rows.put(JSONObject().put("index",index).put("jobID",id).put("identifier",identifier).put("bounds",found.single().visibleBounds.toShortString()))
            }
            if(complete) libraryRows=rows
            complete
        }
        await("Exact optional review completion settled without store request",15000) { ownForeground();policyCompleted() }
        capture("done-equivalent-selected-library");checkpoint(stages[6])
        check(stageIndex==7 && addCount==1 && startCount==1 && doneCount==1);preserveBoundary(full=true)
    }

}
