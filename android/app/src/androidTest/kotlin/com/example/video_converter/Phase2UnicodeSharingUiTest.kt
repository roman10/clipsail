package com.example.video_converter

import android.content.ComponentName
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.os.SystemClock
import android.util.Log
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.UiObject2
import androidx.test.uiautomator.Until
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.nio.file.Files
import java.security.MessageDigest
import java.time.Duration
import java.time.Instant

/** Source-only current475 observer. Host owns builds, full raw preservation,
 * exact grants, retained proofs and independent four-original restoration.
 * No queue admission, Start, encode, export, cleanup, reseed or replay. */
@RunWith(AndroidJUnit4::class)
class Phase2UnicodeSharingUiTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context get() = instrumentation.targetContext
    private val device = UiDevice.getInstance(instrumentation)
    private val source = "475b5d7cdb469da16aa1d7141c65444b0e216776"
    private val fixtureSHA = "a306fc5eae66d96bf2cad6ea85e1be713e154b09c6acb9c2e255da9eb8dc58af"
    private val expectedName = "a".repeat(127) + "\uD83D\uDE00"
    private val providerName = expectedName + ".mp4"
    private val facts = "111.4 KB · 00:03 · Video · 240p"
    private val stages = listOf("unicodeStagedBeforeReview", "unicodeReviewedNoAdmission")
    private lateinit var binding: JSONObject
    private lateinit var evidence: File
    private lateinit var run: String
    private var prior = emptyMap<String, String>()
    private var priorInputs = emptySet<String>()
    private var attempt = ""
    private var displayObservation: Any = JSONObject.NULL
    private var started = 0L
    private var bindingSHA = ""
    private var checkpointIndex = 0
    private fun keys(j: JSONObject) = j.keys().asSequence().toSet()
    private fun hex(value: String, size: Int) = value.matches(Regex("[a-f0-9]{$size}"))
    private fun hash(bytes: ByteArray) = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
    private fun hash(file: File): String {
        check(file.isFile && !Files.isSymbolicLink(file.toPath()))
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { stream ->
            val buffer = ByteArray(65536)
            while (true) { val n = stream.read(buffer); if (n < 0) break; digest.update(buffer, 0, n) }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }
    private fun donorAPK(): File {
        // Shell package visibility is independent of the receiver's PROCESS_TEXT
        // queries. Fixed package token: no quotes, names, URI or caller path.
        val output = device.executeShellCommand("pm path dev.clipsail.senddonor")
        val line = output.removeSuffix("\n")
        check(!line.contains('\n') && !line.contains('\r') && line.startsWith("package:"))
        val path = line.removePrefix("package:")
        check(path.matches(Regex("/data/app/~~[A-Za-z0-9_=-]+/dev\\.clipsail\\.senddonor-[A-Za-z0-9_=-]+/base\\.apk")))
        val file = File(path)
        check(file.canonicalFile == file.absoluteFile && file.isFile && !Files.isSymbolicLink(file.toPath()))
        return file
    }
    private fun owned(relative: String): File {
        check(relative.split('/').none { it.isEmpty() || it == "." || it == ".." })
        val base = context.filesDir.canonicalFile
        var file = base
        for (part in relative.split('/')) { file = File(file, part); check(!Files.isSymbolicLink(file.toPath())) }
        check(file.canonicalFile == file.absoluteFile && file.path.startsWith(base.path + "/")); return file
    }
    private fun json(file: File): JSONObject {
        check(file.isFile && !Files.isSymbolicLink(file.toPath()) && file.length() in 1L..65536L)
        return JSONObject(file.readText(Charsets.UTF_8))
    }
    private fun fingerprints() = listOf("jobs", "results", "exports", "queue").flatMap { root ->
        owned(root).walkTopDown().filter { it.isFile }.map { it.relativeTo(context.filesDir.canonicalFile).path to hash(it) }.toList()
    }.toMap()
    private val retainedInputName = Regex("import-(?:[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}|[0-9]{16}-[a-f0-9]{1,8})")
    private fun inputs(): Set<String> {
        val directory = owned("inputs")
        check(directory.isDirectory && directory.canonicalFile == directory.absoluteFile)
        return checkNotNull(directory.listFiles()) { "Retained inputs cannot be enumerated" }.map {
            check(it.isDirectory && !Files.isSymbolicLink(it.toPath()) && it.canonicalFile == it.absoluteFile &&
                it.parentFile.canonicalFile == directory && retainedInputName.matches(it.name))
            it.name
        }.toSet()
    }
    private fun labels(label: String): List<UiObject2> = (device.findObjects(By.pkg(context.packageName).desc(label)) +
        device.findObjects(By.pkg(context.packageName).text(label))).distinctBy { it.visibleBounds.toShortString() + it.className }
        .filter { it.visibleBounds.width() > 0 && it.visibleBounds.height() > 0 }
    private fun await(label: String, millis: Long = 30000, check: () -> Boolean) {
        val end = SystemClock.elapsedRealtime() + millis
        while (SystemClock.elapsedRealtime() < end) {
            val ready = try { check() } catch (_: androidx.test.uiautomator.StaleObjectException) { false }
            if (ready) return
            SystemClock.sleep(100)
        }
        capture("timeout"); throw AssertionError(label)
    }
    private fun capture(name: String) {
        if (!::evidence.isInitialized) return
        check(!File(evidence, "$name.xml").exists() && !File(evidence, "$name.png").exists())
        device.dumpWindowHierarchy(File(evidence, "$name.xml")); check(device.takeScreenshot(File(evidence, "$name.png")))
    }
    @Before fun preflight() {
        val args = InstrumentationRegistry.getArguments()
        assertEquals("current475-unicode-single-send-no-admission-v1", args.getString("phase2UnicodePermit"))
        assertEquals("emulator-5592", args.getString("phase2UnicodeSerial"))
        assertEquals("video_converter_phase0_16kb", device.executeShellCommand("getprop ro.boot.qemu.avd_name").trim())
        assertEquals("1", device.executeShellCommand("getprop ro.kernel.qemu").trim())
        assertEquals("16384", device.executeShellCommand("getconf PAGE_SIZE").trim())
        assertEquals("com.example.video_converter", context.packageName)
        assertTrue(context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0)
        run = checkNotNull(args.getString("phase2UnicodeCaseRun")); check(hex(run, 32))
        val raw = checkNotNull(args.getString("phase2UnicodeBinding")); check(raw.toByteArray(Charsets.UTF_8).size <= 16384)
        binding = JSONObject(raw)
        bindingSHA = hash(raw.toByteArray(Charsets.UTF_8))
        assertEquals(setOf("caseRun", "productSource", "apkSHA256", "compileBindingSHA256", "donorAPK_SHA256",
            "fixtureSHA256", "receiverBaselineManifestSHA256", "donorBaselineManifestSHA256", "receiverUID", "donorUID",
            "donorEventsPrefixSHA256", "donorEventsPrefixBytes", "receiverProviderOpensBefore", "preflightPassed"), keys(binding))
        assertEquals(run, binding.getString("caseRun")); assertEquals(source, binding.getString("productSource"))
        for (key in listOf("apkSHA256", "compileBindingSHA256", "donorAPK_SHA256", "receiverBaselineManifestSHA256",
            "donorBaselineManifestSHA256", "donorEventsPrefixSHA256")) check(hex(binding.getString(key), 64))
        assertEquals(hash(File(context.applicationInfo.sourceDir)), binding.getString("apkSHA256"))
        assertEquals(hash(donorAPK()), binding.getString("donorAPK_SHA256"))
        assertEquals(fixtureSHA, binding.getString("fixtureSHA256"))
        assertTrue(binding.opt("preflightPassed") is Boolean && binding.getBoolean("preflightPassed"))
        assertEquals(android.os.Process.myUid(), binding.getInt("receiverUID")); assertEquals(10221, binding.getInt("receiverUID"))
        assertEquals(10213, binding.getInt("donorUID")); check(binding.getLong("donorEventsPrefixBytes") in 1299L..60000L)
        assertEquals(binding.getString("receiverProviderOpensBefore"), owned("input-provider-opens.txt").readText())
        prior = fingerprints(); priorInputs = inputs()
        for (job in owned("jobs").listFiles().orEmpty().filter { it.extension == "json" })
            check(json(job).getString("state") !in setOf("inspecting", "processing", "validating"))
        val base = checkNotNull(context.getExternalFilesDir(null)).canonicalFile
        val parent = File(base, "phase2-android-unicode-sharing")
        check(!Files.isSymbolicLink(parent.toPath()))
        val fresh = File(parent, run); check(!fresh.exists() && fresh.mkdirs() && fresh.canonicalFile == fresh.absoluteFile)
        evidence = fresh
        for (stage in stages) check(!File(evidence, "$stage-host-ack.json").exists())
        started = SystemClock.elapsedRealtime()
        context.startActivity(context.packageManager.getLaunchIntentForPackage(context.packageName)!!
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK))
        assertTrue(device.wait(Until.hasObject(By.pkg(context.packageName)), 30000)); capture("initial")
    }
    private fun receipt() {
        val added = inputs() - priorInputs; assertEquals(1, added.size)
        attempt = added.single().removePrefix("import-")
        check(attempt.matches(Regex("[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}")))
        val value = json(owned("inputs/import-$attempt/input.json"))
        assertEquals(setOf("schemaVersion", "attempt", "kind", "file", "bytes", "sha256", "displayName"), keys(value))
        assertEquals(1, value.getInt("schemaVersion")); assertEquals(attempt, value.getString("attempt"))
        assertEquals("files", value.getString("kind")); assertEquals("source.media", value.getString("file"))
        assertEquals(111399L, value.getLong("bytes")); assertEquals(fixtureSHA, value.getString("sha256"))
        assertEquals(fixtureSHA, hash(owned("inputs/import-$attempt/source.media")))
        assertEquals(expectedName, value.getString("displayName")); assertEquals(128, expectedName.codePointCount(0, expectedName.length))
        assertEquals(expectedName, String(expectedName.toByteArray(Charsets.UTF_8), Charsets.UTF_8))
        val journal = json(owned("input-attempts/$attempt.json"))
        assertEquals(setOf("schemaVersion", "attempt", "kind", "phase", "error"), keys(journal))
        assertEquals(1, journal.getInt("schemaVersion")); assertEquals(attempt, journal.getString("attempt"))
        assertEquals("files", journal.getString("kind")); assertEquals("staged", journal.getString("phase")); assertTrue(journal.isNull("error"))
        assertEquals(prior, fingerprints())
        assertEquals(binding.getString("receiverProviderOpensBefore"), owned("input-provider-opens.txt").readText())
    }
    private fun sourceCard(): Boolean {
        check(device.currentPackageName == context.packageName)
        val combined = labels("$expectedName\n$facts")
        val names = labels(expectedName); val metadata = labels(facts)
        check(combined.size <= 1 && names.size <= 1 && metadata.size <= 1)
        if (combined.size == 1) {
            val node = combined.single()
            displayObservation = JSONObject().put("shape", "merged").put("label", node.contentDescription ?: node.text)
                .put("bounds", node.visibleBounds.toShortString()); return true
        }
        if (names.size == 1 && metadata.size == 1) {
            val name = names.single().visibleBounds; val detail = metadata.single().visibleBounds
            if (name.left != detail.left || name.bottom > detail.top || detail.top - name.bottom > 8) return false
            displayObservation = JSONObject().put("shape", "split").put("label", expectedName).put("facts", facts)
                .put("nameBounds", name.toShortString()).put("factsBounds", detail.toShortString()); return true
        }
        return false
    }
    private fun checkpoint(stage: String) {
        assertEquals(stages.indexOf(stage), checkpointIndex)
        receipt()
        val marker = JSONObject().put("schemaVersion", 1).put("caseRun", run).put("productSource", source)
            .put("stage", stage).put("stageIndex", stages.indexOf(stage)).put("bindingSHA256", bindingSHA)
            .put("apkSHA256", binding.getString("apkSHA256")).put("compileBindingSHA256", binding.getString("compileBindingSHA256"))
            .put("donorAPK_SHA256", binding.getString("donorAPK_SHA256")).put("fixtureSHA256", fixtureSHA)
            .put("providerDisplayName", providerName).put("receiptDisplayName", expectedName).put("inputAttempt", attempt)
            .put("receiptSHA256", hash(owned("inputs/import-$attempt/input.json"))).put("displayObservation", displayObservation)
            .put("startTapCount", 0).put("queueAdmissionCount", 0).put("elapsedRealtimeMs", SystemClock.elapsedRealtime())
        val bytes = marker.toString().toByteArray(Charsets.UTF_8)
        val output = File(evidence, "$stage-marker.json"); check(!output.exists()); output.writeBytes(bytes)
        Log.i("Phase2Unicode", "PHASE2_ANDROID_UNICODE_V1_OBSERVED " + marker.toString())
        await("Independent host Unicode checkpoint $stage", 30000) {
            val ack = File(evidence, "$stage-host-ack.json")
            if (!ack.isFile) false else {
                check(ack.length() in 1L..8192L)
                val value = json(ack)
                assertEquals(setOf("schemaVersion", "caseRun", "productSource", "apkSHA256", "stage", "markerSHA256",
                    "hostAuditPassed", "priorReceiverPreserved", "donorPrefixAndOriginalPreserved", "actualCrossUIDReadGrantVerified",
                    "exactReceiptNameVerified", "zeroAdmissionJobsEncodesVerified"), keys(value))
                assertEquals(1, value.getInt("schemaVersion")); assertEquals(run, value.getString("caseRun"))
                assertEquals(source, value.getString("productSource")); assertEquals(binding.getString("apkSHA256"), value.getString("apkSHA256"))
                assertEquals(stage, value.getString("stage")); assertEquals(hash(bytes), value.getString("markerSHA256"))
                for (key in listOf("hostAuditPassed", "priorReceiverPreserved", "donorPrefixAndOriginalPreserved",
                    "actualCrossUIDReadGrantVerified", "exactReceiptNameVerified", "zeroAdmissionJobsEncodesVerified"))
                    assertTrue(value.opt(key) is Boolean && value.getBoolean(key))
                true
            }
        }
        checkpointIndex++
    }
    @Test fun realUnicodeSendRetainsWholeSupplementaryCodePointWithoutAdmission() {
        context.startActivity(Intent().setComponent(ComponentName("dev.clipsail.senddonor", "dev.clipsail.senddonor.UnicodeShareActivity"))
            .putExtra("delivery", run).putExtra("eventsPrefixBytes", binding.getLong("donorEventsPrefixBytes"))
            .putExtra("eventsPrefixSHA256", binding.getString("donorEventsPrefixSHA256")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        assertTrue(device.wait(Until.hasObject(By.pkg("dev.clipsail.senddonor")), 15000))
        val send = device.findObjects(By.pkg("dev.clipsail.senddonor").text("Send Unicode clip to ClipSail"))
            .filter { it.isEnabled && it.isClickable && it.visibleBounds.height() >= 40 }
        assertEquals(1, send.size); send.single().click()
        await("One actual Unicode delivery staged") { device.currentPackageName == context.packageName && labels("Shared media is ready to review.").isNotEmpty() }
        receipt(); capture("unicode-staged"); checkpoint(stages[0])
        val review = labels("Review").filter { it.isEnabled && it.isClickable && it.visibleBounds.height() >= 40 }
        assertEquals(1, review.size); review.single().click()
        await("Exact Unicode source name and facts") { labels("What would you like to do?").isNotEmpty() && sourceCard() }
        val ledger = json(owned("input-retention/$attempt.json"))
        assertEquals(setOf("schemaVersion", "attempt", "bytes", "sha256", "startedAt", "expiresAt", "expired"), keys(ledger))
        assertEquals(1, ledger.getInt("schemaVersion")); assertEquals(attempt, ledger.getString("attempt"))
        assertEquals(111399L, ledger.getLong("bytes")); assertEquals(fixtureSHA, ledger.getString("sha256"))
        assertTrue(ledger.opt("expired") is Boolean && !ledger.getBoolean("expired"))
        assertEquals(Duration.ofDays(7), Duration.between(Instant.parse(ledger.getString("startedAt")), Instant.parse(ledger.getString("expiresAt"))))
        assertTrue(Instant.now().isBefore(Instant.parse(ledger.getString("expiresAt"))))
        capture("unicode-reviewed"); checkpoint(stages[1])
        check(SystemClock.elapsedRealtime() - started < 180000)
    }
    @After fun preserve() {
        if (!::evidence.isInitialized) return
        capture("final"); assertEquals(prior, fingerprints())
        // Root retains current inputs and all evidence, then restores all four originals.
    }
}
