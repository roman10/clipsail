package com.example.video_converter

import android.content.Intent
import android.content.pm.ApplicationInfo
import android.os.Build
import android.os.SystemClock
import android.provider.Settings
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.Configurator
import androidx.test.uiautomator.Direction
import androidx.test.uiautomator.StaleObjectException
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.UiObject2
import org.json.JSONObject
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.nio.file.Files
import java.nio.file.StandardOpenOption
import java.security.MessageDigest
import java.util.regex.Pattern

/** Source preparation only. Root must freshly compile/review this exact source,
 * bind all empty constants, and independently prove a new owned-device fixture.
 * It never creates jobs/fixtures, injects state, saves, retries or cancels work.
 * The two-job fixture must have been produced by normal product import/encode/
 * admission. A sufficiently long real second encode is a future dependency;
 * completion before the concurrent observations is a retained failure.
 * Native markers are observations, not host ACKs or preservation qualification.
 */
@RunWith(AndroidJUnit4::class)
class FreshQueueConcurrentCompletedResultUiTest {
    private val runtimeReleased = false
    private val expectedProductSource = ""
    private val expectedAppAPK = ""
    private val expectedTestCompileIntent = ""
    private val expectedFixtureBindingSHA256 = ""
    private val permit = "root-reviewed-fresh-queue-concurrent-result-v1"
    private lateinit var device: UiDevice
    private lateinit var files: File
    private lateinit var evidence: File
    private lateinit var binding: JSONObject
    private lateinit var app: String
    private lateinit var run: String
    private lateinit var doneID: String
    private lateinit var activeID: String
    private lateinit var initialActive: JSONObject
    private lateinit var originalQueue: JSONObject
    private lateinit var preserved: Map<String, String>
    private var starts = 0
    private var progressFirst = -1
    private var progressSecond = -1
    private var progressAfterReturn = -1
    private var sequence = 0
    private var deadline = 0L

    private fun requireFact(value: Boolean, message: String) {
        check(value) { message }
    }
    private fun digest(bytes: ByteArray): String = MessageDigest.getInstance("SHA-256")
        .digest(bytes).joinToString("") { "%02x".format(it) }
    private fun owned(relative: String): File {
        requireFact(!relative.startsWith('/') && relative.split('/').none {
            it.isBlank() || it == "." || it == ".."
        }, "Exact private relative path")
        var out = files
        for (part in relative.split('/')) {
            out = File(out, part)
            requireFact(!Files.isSymbolicLink(out.toPath()), "No linked private component")
        }
        requireFact(out.canonicalPath.startsWith(files.canonicalPath + "/"), "Owned private descendant")
        return out
    }
    private fun wholeHash(file: File): String {
        requireFact(file.isFile && !Files.isSymbolicLink(file.toPath()), "Regular owned body")
        val size = file.length()
        val modified = file.lastModified()
        val hash = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buffer = ByteArray(65536)
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                hash.update(buffer, 0, count)
            }
        }
        requireFact(file.length() == size && file.lastModified() == modified, "Stable whole body read")
        return hash.digest().joinToString("") { "%02x".format(it) }
    }
    private fun read(relative: String): JSONObject {
        val file = owned(relative)
        requireFact(file.isFile && file.length() in 1..65536, "Bounded regular JSON")
        val body = file.inputStream().use { input ->
            val buffer = ByteArray(65537)
            var length = 0
            while (length < buffer.size) {
                val count = input.read(buffer, length, buffer.size - length)
                if (count < 0) break
                length += count
            }
            requireFact(length in 1..65536 && input.read() == -1, "Complete bounded JSON body")
            buffer.copyOf(length)
        }
        return JSONObject(body.toString(Charsets.UTF_8))
    }
    private fun job(id: String) = read("jobs/$id.json")
    private fun queue() = read("queue/queue.json")
    private fun keys(value: JSONObject) = value.keys().asSequence().toSet()
    private fun capture(label: String) {
        if (!::evidence.isInitialized) return
        val prefix = "${sequence++}-$label-${SystemClock.elapsedRealtime()}"
        device.dumpWindowHierarchy(File(evidence, "$prefix.xml"))
        requireFact(device.takeScreenshot(File(evidence, "$prefix.png")), "Retain actual screenshot")
    }
    private fun waitFor(label: String, milliseconds: Long = 15000, check: () -> Boolean) {
        val until = minOf(deadline, SystemClock.elapsedRealtime() + milliseconds)
        while (SystemClock.elapsedRealtime() < until) {
            val ready = try { check() } catch (_: StaleObjectException) { false }
            if (ready) return
            SystemClock.sleep(80)
        }
        capture("timeout")
        throw AssertionError(label)
    }
    private fun nodes(label: String): List<UiObject2> =
        (device.findObjects(By.pkg(app).desc(label)) + device.findObjects(By.pkg(app).text(label)))
            .filter { it.visibleBounds.width() > 0 && it.visibleBounds.height() > 0 }
            .distinctBy { it.visibleBounds.toShortString() + it.className }
    private fun visible(label: String) = nodes(label).isNotEmpty()
    private fun buttons(label: String): List<UiObject2> = nodes(label).mapNotNull { leaf ->
        var node: UiObject2? = leaf
        var depth = 0
        while (node != null && node.className != "android.widget.Button" && depth++ < 4) node = node.parent
        node?.takeIf { it.applicationPackage == app && it.className == "android.widget.Button" }
    }.distinctBy { it.visibleBounds.toShortString() }
    private fun percent(): Int? {
        val pattern = Pattern.compile("(?:[0-9]{1,2}|100)%")
        val values = (device.findObjects(By.pkg(app).desc(pattern)) + device.findObjects(By.pkg(app).text(pattern)))
            .filter { it.visibleBounds.width() > 0 && it.visibleBounds.height() > 0 }
            .mapNotNull { (it.contentDescription ?: it.text)?.removeSuffix("%")?.toIntOrNull() }.toSet()
        requireFact(values.size <= 1, "One actual current Now percentage")
        return values.singleOrNull()
    }
    private fun foreground() = requireFact(device.currentPackageName == app, "Same ordinary app foreground")
    private fun seek(label: String, active: Boolean = false) {
        for (direction in listOf(Direction.DOWN, Direction.UP)) repeat(8) {
            foreground()
            if (active) processing()
            if (visible(label)) return
            val scrolls = device.findObjects(By.pkg(app).scrollable(true))
            requireFact(scrolls.size == 1, "One current page scroll owner")
            scrolls.single().scroll(direction, .65f)
        }
        capture("unlocated")
        throw AssertionError("Actual visible label missing: $label")
    }
    private fun tap(label: String, active: Boolean = false) {
        seek(label, active)
        foreground()
        if (active) processing()
        val choices = buttons(label)
        requireFact(choices.size == 1 && choices.single().isEnabled && choices.single().isClickable,
            "One actual enabled action: $label")
        choices.single().click() // Exactly one tap; never retry an ambiguous mutation.
    }
    private fun disabled(label: String) {
        seek(label, true)
        val choices = buttons(label)
        requireFact(choices.size == 1 && !choices.single().isEnabled, "Exclusive action disabled: $label")
    }
    private fun memberships(q: JSONObject): Map<String, String> {
        requireFact(q.getString("id") == originalQueue.getString("id"), "Same Queue identity")
        val members = q.getJSONArray("members")
        requireFact(members.length() == 2, "Exact two-member fresh Queue")
        val result = mutableMapOf<String, String>()
        for (index in 0 until members.length()) {
            val member = members.getJSONObject(index)
            requireFact(keys(member) == setOf("jobId", "state"), "Exact ordinary Queue member")
            requireFact(result.put(member.getString("jobId"), member.getString("state")) == null,
                "Distinct current Queue owners")
        }
        requireFact(result.keys == setOf(doneID, activeID), "Only the two explicit fresh owners")
        return result
    }
    private fun invariant(wholeBodies: Boolean = true) {
        requireFact(owned("jobs").listFiles()?.map { it.name }?.toSet() == setOf("$doneID.json", "$activeID.json"),
            "No third job, temporary metadata or prior populated Queue")
        for ((path, sha) in preserved) {
            if (wholeBodies || path == "jobs/$doneID.json") {
                requireFact(wholeHash(owned(path)) == sha, "Whole immutable body unchanged: $path")
            }
        }
        val current = job(activeID)
        val mutable = setOf("state", "updatedAt", "revision", "runCount", "encodeAttempts", "actual",
            "resultPath", "resultBytes", "resultSha256", "error", "oversizedPath", "oversizedBytes", "oversizedSha256")
        requireFact(keys(current) == keys(initialActive), "Unchanged ordinary active job schema")
        for (key in keys(initialActive) - mutable) requireFact(current.get(key).toString() == initialActive.get(key).toString(),
            "Active immutable request/source/export field unchanged: $key")
        requireFact(current.getString("exportState") == "none" && current.isNull("exportAttemptId"), "No external export")
        requireFact(memberships(queue())[doneID] == "completed", "Completed Queue owner remains completed")
    }
    private fun processing() {
        invariant(false)
        val current = job(activeID)
        requireFact(current.getString("state") == "processing" && current.getInt("runCount") == 1 &&
            current.getInt("encodeAttempts") in 0..1 && memberships(queue())[activeID] == "running" &&
            !queue().getBoolean("stopAfterCurrent"),
            "Actual real encode still processing; early completion cannot qualify concurrency")
    }
    private fun marker(stage: String, active: Boolean) {
        invariant()
        if (active) processing()
        capture(stage)
        if (active) processing()
        val observedJob = job(activeID)
        if (active) requireFact(observedJob.getString("state") == "processing", "Marker observes actual processing")
        val packet = JSONObject().put("version", 1).put("caseRun", run).put("stage", stage)
            .put("productSource", expectedProductSource).put("fixtureBindingSHA256", expectedFixtureBindingSHA256)
            .put("completedJobID", doneID).put("activeJobID", activeID).put("activeJob", observedJob)
            .put("queue", queue()).put("realUIStartCount", starts).put("elapsedRealtimeMs", SystemClock.elapsedRealtime())
            .put("progressFirst", progressFirst).put("progressSecond", progressSecond).put("progressAfterReturn", progressAfterReturn)
            .put("saveCount", 0).put("retryCount", 0).put("cancelCount", 0)
            .put("hostACKClaimed", false).put("independentPreservationClaimed", false)
        Files.write(File(evidence, "$stage.json").toPath(), packet.toString().toByteArray(Charsets.UTF_8),
            StandardOpenOption.CREATE_NEW, StandardOpenOption.WRITE)
    }

    @Test fun freshCompletedResultAndDetailsDuringAnotherRealQueueEncode() {
        requireFact(runtimeReleased, "Default-disabled source; Root actual compile/review/release required")
        val arguments = InstrumentationRegistry.getArguments()
        requireFact(arguments.getString("freshQueueConcurrentPermit") == permit, "Exact Root execution permit")
        requireFact(expectedProductSource.matches(Regex("[a-f0-9]{40}")) && listOf(expectedAppAPK,
            expectedTestCompileIntent, expectedFixtureBindingSHA256).all { it.matches(Regex("[a-f0-9]{64}")) },
            "Unresolved actual source/APK/test-intent/fixture pins before target access")
        requireFact(arguments.getString("freshQueueConcurrentCompileIntentSHA256") == expectedTestCompileIntent,
            "Actual reviewed test compile intent")
        val raw = arguments.getString("freshQueueConcurrentFixtureBinding") ?: error("Actual Root fixture binding required")
        requireFact(raw.toByteArray(Charsets.UTF_8).size <= 16384 && digest(raw.toByteArray(Charsets.UTF_8)) == expectedFixtureBindingSHA256,
            "Exact bounded actual Root fixture proof bytes")
        binding = JSONObject(raw)
        run = binding.getString("caseRun")
        requireFact(run.matches(Regex("[a-f0-9]{32}")) && binding.getInt("version") == 1 &&
            binding.getString("productSource") == expectedProductSource && binding.getBoolean("ownedFreshDevice") &&
            binding.getBoolean("noPriorJobsBeforeFixture") && binding.getBoolean("fixtureCreatedByProductUI") &&
            binding.getString("productEntryPoint") == "lib/main.dart" && binding.getString("admissionMode") == "debug-internal-pro",
            "Independent Root-owned fresh-device/product-UI fixture authority; never an old Queue")
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val context = instrumentation.targetContext
        app = context.packageName
        requireFact(app == binding.getString("appPackage") && (context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0,
            "Exact ordinary Debug target identity")
        requireFact(wholeHash(File(context.applicationInfo.sourceDir)) == expectedAppAPK &&
            Build.FINGERPRINT == binding.getString("deviceFingerprint") &&
            Settings.Secure.getString(context.contentResolver, Settings.Secure.ANDROID_ID) == binding.getString("androidID"),
            "Exact actual candidate and independently owned device")
        device = UiDevice.getInstance(instrumentation)
        files = context.filesDir.canonicalFile
        doneID = binding.getString("completedJobID"); activeID = binding.getString("readyJobID")
        requireFact(doneID != activeID && listOf(doneID, activeID).all { it.matches(Regex("[0-9]{16}-[a-f0-9]{16}")) },
            "Two distinct actual current fixture jobs")
        // Target-owned external observations stay outside the private job tree.
        val evidenceRoot = requireNotNull(context.getExternalFilesDir(null))
        evidence = File(evidenceRoot, "fresh-queue-concurrent/$run")
        requireFact(!evidence.exists() && evidence.mkdirs(), "Exclusive new TEST-owned evidence namespace")
        deadline = SystemClock.elapsedRealtime() + 600000
        val config = Configurator.getInstance()
        val previousIdle = config.waitForIdleTimeout
        try {
            config.setWaitForIdleTimeout(0)
            val done = job(doneID); initialActive = job(activeID); originalQueue = queue()
            requireFact(done.getString("id") == doneID && initialActive.getString("id") == activeID &&
                done.getInt("schemaVersion") == 2 && initialActive.getInt("schemaVersion") == 2 &&
                done.getString("state") == "completed" && initialActive.getString("state") == "ready" &&
                initialActive.getInt("runCount") == 0 && initialActive.getInt("encodeAttempts") == 0,
                "Actual completed receipt-backed job plus never-started ready job")
            requireFact(done.getString("inputPath") != initialActive.getString("inputPath"), "Distinct committed private imports")
            requireFact(memberships(originalQueue) == mapOf(doneID to "completed", activeID to "waiting") &&
                originalQueue.getBoolean("stopAfterCurrent"), "Exact product-paused fresh two-job Queue")
            val facts = binding.getJSONObject("preservedFilesSHA256")
            preserved = facts.keys().asSequence().associateWith { facts.getString(it) }
            val resultPath = done.getString("resultPath")
            val receiptPath = resultPath.substringBeforeLast('/') + "/artifact.json"
            val required = setOf("jobs/$doneID.json", done.getString("inputPath"), initialActive.getString("inputPath"),
                done.getString("inputPath").substringBeforeLast('/') + "/input.json",
                initialActive.getString("inputPath").substringBeforeLast('/') + "/input.json", resultPath, receiptPath)
            requireFact(preserved.keys == required && preserved.values.all { it.matches(Regex("[a-f0-9]{64}")) },
                "Whole completed job/result/receipt and both source/import receipt authorities")
            requireFact(wholeHash(owned("jobs/$activeID.json")) == binding.getString("readyJobSHA256") &&
                wholeHash(owned("queue/queue.json")) == binding.getString("queueSHA256"), "Exact ready job/Queue starting bytes")
            for (record in listOf(done, initialActive)) {
                val input = owned(record.getString("inputPath"))
                requireFact(input.length() == record.getLong("sourceBytes") &&
                    wholeHash(input) == record.getString("sourceSha256"), "Exact whole current job source identity")
            }
            requireFact(resultPath.startsWith("results/$doneID/") && resultPath.endsWith(".mp4") &&
                owned(resultPath).length() == done.getLong("resultBytes") &&
                wholeHash(owned(resultPath)) == done.getString("resultSha256"), "Actual completed MP4 body joins")
            val receipt = read(receiptPath)
            requireFact(receipt.getInt("schemaVersion") == 1 && receipt.optString("disposition", "completed") == "completed" &&
                receipt.getString("sha256") == done.getString("resultSha256") && receipt.getLong("bytes") == done.getLong("resultBytes") &&
                receipt.getString("sourceSha256") == done.getString("sourceSha256") &&
                receipt.getLong("sourceBytes") == done.getLong("sourceBytes") &&
                receipt.getString("file") == resultPath.substringAfterLast('/'), "Actual completed receipt joins")
            invariant()
            val launch = context.packageManager.getLaunchIntentForPackage(app) ?: error("Normal app launch missing")
            requireFact(launch.component?.className == "com.example.video_converter.MainActivity", "Ordinary main Activity, no harness")
            context.startActivity(launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            waitFor("Normal app foreground") { device.currentPackageName == app }
            val tab = Pattern.compile("(?s)(?:[0-9]+\\n)?Queue\\nTab 2 of 3")
            waitFor("Actual bottom Queue tab") { device.findObjects(By.pkg(app).desc(tab)).size == 1 }
            val queueTab = device.findObjects(By.pkg(app).desc(tab)).single()
            requireFact(queueTab.isEnabled && queueTab.isClickable &&
                queueTab.visibleBounds.top > device.displayHeight / 2, "Actual enabled bottom Queue tab")
            queueTab.click()
            seek("Continue queue")
            marker("beforeRealStart", false)
            tap("Continue queue"); starts++
            waitFor("Durable actual processing after the one UI Continue", 30000) {
                job(activeID).getString("state") == "processing" && memberships(queue())[activeID] == "running"
            }
            seek("Cancel this file", true) // Observe only; never activate cancellation.
            waitFor("First real native progress on this run", 30000) {
                processing(); val value = percent()
                if (value != null && value in 1..98) { progressFirst = value; true } else false
            }
            waitFor("Actual current encode percentage advances", 30000) {
                processing(); val value = percent()
                if (value != null && value > progressFirst && value < 100) { progressSecond = value; true } else false
            }
            marker("actualProcessing", true)
            tap("View result", true)
            waitFor("Verified completed Result during Queue encode") {
                processing(); visible("Your result") && !visible("Checking your result…") && !visible("Result unavailable")
            }
            seek("How saving works", true)
            disabled("Rename result"); disabled("Save to Gallery"); disabled("Save to Files"); disabled("Share")
            marker("completedResultReadOnly", true)
            tap("Media details", true)
            waitFor("Actual read-only completed output Details") { processing(); visible("Media details") }
            seek("Size: ${done.getLong("resultBytes")} bytes", true)
            capture("verifiedOutputSize")
            val streams = receipt.getJSONObject("actual").getJSONArray("streams")
            val video = (0 until streams.length()).map { streams.getJSONObject(it) }
                .single { it.getString("codec_type") == "video" }
            seek("Video 1 codec: ${video.getString("codec_name")}", true)
            capture("verifiedOutputCodec")
            seek("Video 1 dimensions: ${video.getInt("width")} × ${video.getInt("height")} pixels (encoded)", true)
            capture("verifiedOutputDimensions")
            seek("Original details are waiting. Finish the current action, then check again.", true)
            marker("completedOutputDetails", true)
            foreground(); processing()
            requireFact(device.findObjects(By.pkg(app).clazz("android.widget.EditText").focused(true)).isEmpty(),
                "No keyboard ambiguity before Details Back")
            device.pressBack()
            waitFor("Back from Details to same Result") { processing(); visible("Your result") }
            tap("Back to queue", true)
            waitFor("Return to same active Queue") {
                processing(); device.findObjects(By.pkg(app).desc(tab)).size == 1 && !visible("Your result")
            }
            seek("1 done\n1 processing\n0 waiting", true)
            seek("Cancel this file", true)
            waitFor("Native progress continues after read-only navigation", 30000) {
                processing(); val value = percent()
                if (value != null && value > progressSecond && value < 100) { progressAfterReturn = value; true } else false
            }
            marker("returnedToActiveQueue", true)
            // Drain the genuine encode before instrumentation can end its target.
            // No fake hold, explicit cancel, restart or retry is used to do so.
            waitFor("Actual second job completion before instrumentation ends", 480000) {
                val state = job(activeID).getString("state")
                requireFact(state !in setOf("failed", "interrupted", "canceled", "deleted"), "Real second encode failed; never retry")
                state == "completed" && memberships(queue())[activeID] == "completed"
            }
            val completedActive = job(activeID)
            val newResult = completedActive.getString("resultPath")
            requireFact(newResult.startsWith("results/$activeID/") &&
                owned(newResult).length() == completedActive.getLong("resultBytes") &&
                wholeHash(owned(newResult)) == completedActive.getString("resultSha256"), "Actual newly completed whole result body")
            val newReceipt = read(newResult.substringBeforeLast('/') + "/artifact.json")
            requireFact(newReceipt.getInt("schemaVersion") == 1 &&
                newReceipt.optString("disposition", "completed") == "completed" &&
                newReceipt.getString("sha256") == completedActive.getString("resultSha256") &&
                newReceipt.getLong("bytes") == completedActive.getLong("resultBytes") &&
                newReceipt.getString("sourceSha256") == initialActive.getString("sourceSha256") &&
                newReceipt.getLong("sourceBytes") == initialActive.getLong("sourceBytes") &&
                newReceipt.getString("file") == newResult.substringAfterLast('/'), "Real new committed receipt/body/source joins")
            marker("bothActuallyCompleted", false)
            requireFact(starts == 1, "Exactly one explicit real UI queue continuation")
        } finally {
            try { capture("final") } finally { config.setWaitForIdleTimeout(previousIdle) }
        }
    }
}
