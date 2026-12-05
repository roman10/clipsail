package com.example.video_converter

import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.runner.lifecycle.ActivityLifecycleMonitorRegistry
import androidx.test.runner.lifecycle.Stage
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/** Real MainActivity intents + production acquisition bridge, synthetic local
 * provider only. No personal files, provider-original writes or native hooks.
 * Method commands use the same public handler as Dart (reflection only locates
 * the actual bridge, matching PickerRecreationUiTest). UI review is qualified
 * separately; these tests do not establish cross-app/cloud grant lifetime. */
@RunWith(AndroidJUnit4::class)
class InboundAcquisitionUiTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context get() = instrumentation.targetContext
    private val device = UiDevice.getInstance(instrumentation)
    private val owned = mutableSetOf<String>()
    private var priorProtected = emptyMap<String, String>()
    private var priorInputs = emptyMap<String, String>()
    private var priorJobs = emptySet<String>()

    @Before fun launchAndPreserve() {
        context.startActivity(context.packageManager.getLaunchIntentForPackage(context.packageName)!!
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP))
        assertTrue(device.wait(Until.hasObject(By.pkg(context.packageName)), 30_000))
        // Root serializes against conversion/picker suites; never reset data.
        await("idle inbound inbox") { deliveries().isEmpty() }
        priorProtected = fingerprints(listOf("jobs", "results", "exports", "diagnostics"))
        priorInputs = fingerprints(listOf("inputs"))
        priorJobs = File(context.filesDir, "jobs").listFiles().orEmpty().map { it.name }.toSet()
    }
    @After fun preserveAndDismissOnlyOwnDeliveries() {
        // If a test failed while our slow synthetic pipe is active, cancel only
        // that owned attempt through the ordinary production cancellation API.
        for (item in deliveries().filter { it["id"] in owned && it["status"] == "importing" }) {
            item["attempt"]?.let { call("cancelInput", mapOf("attempt" to it)) }
        }
        await("owned acquisitions drain") { deliveries().none { it["id"] in owned && it["status"] == "importing" } }
        for (item in deliveries().filter { it["id"] in owned }) call("inboundDismiss", mapOf("id" to item["id"]))
        val after = fingerprints(listOf("jobs", "results", "exports", "diagnostics"))
        assertEquals("Sharing must not encode, export, or mutate prior durable work", priorProtected, after)
        val inputsAfter = fingerprints(listOf("inputs"))
        for ((path, hash) in priorInputs) assertEquals("Previously committed input changed: $path", hash, inputsAfter[path])
        assertEquals(priorJobs, File(context.filesDir, "jobs").listFiles().orEmpty().map { it.name }.toSet())
    }

    private fun uri(id: String) = DocumentsContract.buildDocumentUri(context.packageName + ".input-fixtures", id)
    private fun sourceHash() = context.assets.open("flutter_assets/assets/fixtures/landscape.mp4").use { hash(it.readBytes()) }
    private fun opens() = File(context.filesDir, "input-provider-opens.txt").takeIf { it.exists() }?.readText()?.trim()?.toInt() ?: 0
    private fun hash(bytes: ByteArray) = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
    private fun fingerprints(roots: List<String>): Map<String, String> = roots.flatMap { root ->
        File(context.filesDir, root).walkTopDown().filter { it.isFile && !java.nio.file.Files.isSymbolicLink(it.toPath()) }.map {
            it.relativeTo(context.filesDir).path to hash(it.readBytes())
        }.toList()
    }.toMap()
    private fun await(label: String, timeout: Long = 30_000, check: () -> Boolean) {
        val end = System.currentTimeMillis() + timeout
        while (System.currentTimeMillis() < end) { if (check()) return; Thread.sleep(50) }
        throw AssertionError("Timed out: $label")
    }
    private fun bridge(): InputPlatform {
        var platform: InputPlatform? = null
        instrumentation.runOnMainSync {
            val host = Stage.values().flatMap { ActivityLifecycleMonitorRegistry.getInstance().getActivitiesInStage(it) }
                .filterIsInstance<MainActivity>().firstOrNull() ?: throw AssertionError("MainActivity missing")
            platform = MainActivity::class.java.getDeclaredField("inputPlatform").apply { isAccessible = true }.get(host) as InputPlatform
        }
        return platform!!
    }
    private fun call(method: String, arguments: Map<String, Any?> = emptyMap(), expectedFailure: String? = null): Any? {
        val done = CountDownLatch(1); var value: Any? = null; var failure: String? = null
        val handler = bridge()
        instrumentation.runOnMainSync {
            handler.onMethodCall(MethodCall(method, arguments), object : MethodChannel.Result {
                override fun success(result: Any?) { value = result; done.countDown() }
                override fun error(code: String, message: String?, details: Any?) { failure = code; done.countDown() }
                override fun notImplemented() { failure = "notImplemented"; done.countDown() }
            })
        }
        assertTrue("Native $method callback did not drain", done.await(30, TimeUnit.SECONDS))
        assertEquals("Native $method failure category", expectedFailure, failure)
        return value
    }
    @Suppress("UNCHECKED_CAST")
    private fun deliveries() = call("inboundList") as List<Map<String, Any?>>
    private fun send(intent: Intent): String {
        val before = deliveries().map { it["id"] }.toSet()
        intent.setClass(context, MainActivity::class.java)
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_GRANT_READ_URI_PERMISSION)
        context.startActivity(intent)
        var id: String? = null
        await("delivery accepted") { id = deliveries().firstOrNull { it["id"] !in before }?.get("id") as? String; id != null }
        owned.add(id!!)
        return id!!
    }
    private fun state(id: String) = deliveries().first { it["id"] == id }
    private fun verifyCommitted(id: String) {
        await("shared private receipt") { state(id)["status"] == "staged" }
        val attempt = state(id)["attempt"] as String
        assertTrue(attempt.matches(Regex("^[A-Za-z0-9-]{8,120}$")))
        val directory = File(context.filesDir, "inputs/import-$attempt")
        val receipt = JSONObject(File(directory, "input.json").readText())
        val copy = File(directory, "source.media")
        assertEquals(1, receipt.getInt("schemaVersion"))
        assertEquals(attempt, receipt.getString("attempt"))
        assertEquals("files", receipt.getString("kind"))
        assertEquals("source.media", receipt.getString("file"))
        assertEquals(copy.length(), receipt.getLong("bytes"))
        assertEquals(sourceHash(), hash(copy.readBytes()))
        assertEquals(hash(copy.readBytes()), receipt.getString("sha256"))
        assertEquals("Provider original must remain unchanged", sourceHash(), hash(File(context.cacheDir, "input-provider-fixture.mp4").readBytes()))
        assertFalse(File(context.filesDir, "inputs/pending-import-$attempt").exists())
    }

    @Test fun singleSendAndWarmViewCommitPrivateCopiesWithoutEncoding() {
        val count = opens()
        val firstDelivery = send(Intent(Intent.ACTION_SEND).setType("video/mp4").putExtra(Intent.EXTRA_STREAM, uri("local")))
        verifyCommitted(firstDelivery)
        val view = send(Intent(Intent.ACTION_VIEW).setDataAndType(uri("local"), "video/mp4"))
        verifyCommitted(view)
        assertEquals(count + 2, opens())
    }
    @Test fun multipleRequiresChoiceAndNeverOpensUnchosenDeniedSource() {
        val count = opens()
        val id = send(Intent(Intent.ACTION_SEND_MULTIPLE).setType("video/mp4")
            .putParcelableArrayListExtra(Intent.EXTRA_STREAM, arrayListOf(uri("denied"), uri("local"))))
        assertEquals("choosing", state(id)["status"])
        assertEquals(2, state(id)["count"])
        Thread.sleep(300)
        assertEquals("No item may be opened before choice", count, opens())
        call("inboundChoose", mapOf("id" to id, "index" to 1))
        verifyCommitted(id)
        assertEquals("Only the chosen item is opened", count + 1, opens())
    }
    @Test fun explicitSharedBatchPreservesOrderDuplicatesAndFailureRowsWithoutJobs() {
        val count = opens()
        val id = send(Intent(Intent.ACTION_SEND_MULTIPLE).setType("video/mp4")
            .putParcelableArrayListExtra(Intent.EXTRA_STREAM, arrayListOf(uri("local"), uri("denied"), uri("local"))))
        assertEquals("choosing", state(id)["status"])
        assertEquals("Arrival cannot read a batch", count, opens())
        @Suppress("UNCHECKED_CAST")
        val result = call("inboundAcquireMany", mapOf("id" to id, "batch" to "inbound-batch-${System.nanoTime()}", "limit" to 20)) as Map<String, Any?>
        @Suppress("UNCHECKED_CAST")
        val entries = result["entries"] as List<Map<String, Any?>>
        assertEquals(listOf(0, 1, 2), entries.map { it["index"] })
        assertEquals(listOf("staged", "failed", "staged"), entries.map { it["status"] })
        assertEquals(false, result["canceled"])
        val attempts = entries.mapNotNull { it["attempt"] as? String }
        assertEquals("Duplicate handles get independent committed receipts", 2, attempts.toSet().size)
        for (attempt in attempts) {
            val directory = File(context.filesDir, "inputs/import-$attempt")
            val receipt = JSONObject(File(directory, "input.json").readText())
            assertEquals(attempt, receipt.getString("attempt"))
            assertEquals(sourceHash(), receipt.getString("sha256"))
            assertEquals(sourceHash(), hash(File(directory, "source.media").readBytes()))
        }
        assertTrue("Consumed batch cannot be replayed", deliveries().none { it["id"] == id })
    }

    @Test fun sharedBatchBoundsAndStaleDeliveryRejectBeforeAnyProviderRead() {
        val count = opens()
        val oversized = send(Intent(Intent.ACTION_SEND_MULTIPLE).setType("video/mp4")
            .putParcelableArrayListExtra(Intent.EXTRA_STREAM, ArrayList(List(21) { uri("local") })))
        call("inboundAcquireMany", mapOf("id" to oversized, "batch" to "too-many-${System.nanoTime()}", "limit" to 20), "tooMany")
        assertEquals(count, opens())
        assertEquals("choosing", state(oversized)["status"])
        call("inboundDismiss", mapOf("id" to oversized))
        call("inboundAcquireMany", mapOf("id" to oversized, "batch" to "stale-batch-${System.nanoTime()}", "limit" to 20), "unavailable")
        assertEquals(count, opens())
    }
    @Test fun sharedBatchTwentyDuplicateHandlesGetTwentyIndependentReceipts() {
        val count = opens()
        val id = send(Intent(Intent.ACTION_SEND_MULTIPLE).setType("video/mp4")
            .putParcelableArrayListExtra(Intent.EXTRA_STREAM, ArrayList(List(20) { uri("local") })))
        @Suppress("UNCHECKED_CAST")
        val result = call("inboundAcquireMany", mapOf("id" to id, "batch" to "twenty-batch-${System.nanoTime()}", "limit" to 20)) as Map<String, Any?>
        @Suppress("UNCHECKED_CAST")
        val entries = result["entries"] as List<Map<String, Any?>>
        assertEquals((0 until 20).toList(), entries.map { it["index"] })
        assertTrue(entries.all { it["status"] == "staged" })
        assertEquals(20, entries.map { it["attempt"] }.toSet().size)
        assertEquals(count + 20, opens())
        for (entry in entries) {
            val directory = File(context.filesDir, "inputs/import-${entry["attempt"]}")
            assertEquals(sourceHash(), hash(File(directory, "source.media").readBytes()))
        }
    }

    @Test fun sharedBatchCancellationRetainsFirstReceiptAndNeverOpensLaterItem() {
        val count = opens()
        val id = send(Intent(Intent.ACTION_SEND_MULTIPLE).setType("video/mp4")
            .putParcelableArrayListExtra(Intent.EXTRA_STREAM, arrayListOf(uri("local"), uri("slow"), uri("local"))))
        val batch = "cancel-batch-${System.nanoTime()}"
        val done = CountDownLatch(1)
        var result: Any? = null; var failure: Throwable? = null
        val caller = Thread {
            try { result = call("inboundAcquireMany", mapOf("id" to id, "batch" to batch, "limit" to 20)) }
            catch (error: Throwable) { failure = error }
            finally { done.countDown() }
        }
        caller.start()
        try {
            await("first commit followed by slow second copy") { opens() == count + 2 }
            call("cancelInput", mapOf("attempt" to batch))
            assertTrue("Canceled batch must drain", done.await(30, TimeUnit.SECONDS))
            assertNull(failure)
            @Suppress("UNCHECKED_CAST")
            val response = result as Map<String, Any?>
            @Suppress("UNCHECKED_CAST")
            val entries = response["entries"] as List<Map<String, Any?>>
            assertEquals(listOf("staged", "canceled", "canceled"), entries.map { it["status"] })
            assertEquals(true, response["canceled"])
            assertEquals("Later source must never be opened", count + 2, opens())
            val first = File(context.filesDir, "inputs/import-${entries[0]["attempt"]}/source.media")
            assertEquals(sourceHash(), hash(first.readBytes()))
        } finally {
            call("cancelInput", mapOf("attempt" to batch))
            caller.join(30_000)
            assertFalse("No live owned native call may escape the test", caller.isAlive)
        }
    }

    @Test fun warmArrivalQueuesBehindActiveReadAndSurvivesItsCancellation() {
        val count = opens()
        val first = send(Intent(Intent.ACTION_SEND).setType("video/mp4").putExtra(Intent.EXTRA_STREAM, uri("slow")))
        await("first native copy") { state(first)["status"] == "importing" && opens() == count + 1 }
        val second = send(Intent(Intent.ACTION_SEND).setType("video/mp4").putExtra(Intent.EXTRA_STREAM, uri("local")))
        assertEquals("waiting", state(second)["status"])
        assertNull(state(second)["attempt"])
        Thread.sleep(300)
        assertEquals("Busy arrival must not overlap provider reads", count + 1, opens())
        call("cancelInput", mapOf("attempt" to state(first)["attempt"]))
        await("canceled first delivery") { state(first)["status"] == "failed" }
        verifyCommitted(second)
        assertEquals(count + 2, opens())
    }
    @Test fun malformedDeliveryIsVisibleAndDoesNotOpenProvider() {
        val count = opens()
        val id = send(Intent(Intent.ACTION_SEND).setType("video/mp4").putExtra(Intent.EXTRA_STREAM, Uri.parse("https://example.invalid/synthetic-not-readable")))
        assertEquals("failed", state(id)["status"])
        assertEquals("unavailable", state(id)["error"])
        assertNull(state(id)["attempt"])
        assertEquals(count, opens())
    }
}
