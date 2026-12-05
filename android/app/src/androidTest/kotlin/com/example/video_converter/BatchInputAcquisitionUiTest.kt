package com.example.video_converter

import android.content.Intent
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.runner.lifecycle.ActivityLifecycleMonitorRegistry
import androidx.test.runner.lifecycle.Stage
import androidx.test.uiautomator.*
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.Rule
import org.junit.rules.TestWatcher
import org.junit.runner.Description
import org.junit.runner.RunWith
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/** Actual system Files multi-selection against uniquely named synthetic sources.
 * Never installs, resets private data, creates conversion jobs or touches cloud.
 * The host must serialize this suite against other media/picker suites. */
@RunWith(AndroidJUnit4::class)
class BatchInputAcquisitionUiTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context get() = instrumentation.targetContext
    private val device = UiDevice.getInstance(instrumentation)
    private var batchID: String? = null
    private var pending: Reply? = null
    private var baseline = emptyMap<String, String>()
    private var oldInputs = emptyMap<String, String>()
    @get:Rule val evidence = object : TestWatcher() {
        override fun failed(error: Throwable, description: Description) {
            val directory = File(context.getExternalFilesDir(null), "phase2-batch-actions").apply { mkdirs() }
            device.dumpWindowHierarchy(File(directory, "failure-${description.methodName}.xml"))
            device.takeScreenshot(File(directory, "failure-${description.methodName}.png"))
        }
    }
    private class Reply : MethodChannel.Result {
        val done = CountDownLatch(1)
        var value: Any? = null
        var error: String? = null
        override fun success(result: Any?) { value = result; done.countDown() }
        override fun error(code: String, message: String?, details: Any?) { error = code; done.countDown() }
        override fun notImplemented() { error = "notImplemented"; done.countDown() }
    }
    @Before fun launch() {
        context.startActivity(context.packageManager.getLaunchIntentForPackage(context.packageName)!!
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK))
        assertTrue(device.wait(Until.hasObject(By.pkg(context.packageName)), 30_000))
        baseline = fingerprints(listOf("jobs", "results", "exports", "diagnostics"))
        oldInputs = fingerprints(listOf("inputs"))
    }
    @After fun preserve() {
        if (pending?.done?.count != 0L && batchID != null) {
            val cancel = invoke("cancelInput", mapOf("attempt" to batchID))
            assertTrue(cancel.done.await(30, TimeUnit.SECONDS))
            assertTrue(pending!!.done.await(30, TimeUnit.SECONDS))
        }
        assertEquals("Batch acquisition must not encode/export or mutate saved work", baseline,
            fingerprints(listOf("jobs", "results", "exports", "diagnostics")))
        val after = fingerprints(listOf("inputs"))
        for ((path, value) in oldInputs) assertEquals("Prior input changed: $path", value, after[path])
    }
    private fun hash(bytes: ByteArray) = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
    private fun fingerprints(roots: List<String>) = roots.flatMap { root ->
        File(context.filesDir, root).walkTopDown().filter { it.isFile && !java.nio.file.Files.isSymbolicLink(it.toPath()) }
            .map { it.relativeTo(context.filesDir).path to hash(it.readBytes()) }.toList()
    }.toMap()
    private fun opens() = File(context.filesDir, "input-provider-opens.txt").takeIf { it.exists() }?.readText()?.trim()?.toInt() ?: 0
    private fun bridge(): InputPlatform {
        var platform: InputPlatform? = null
        instrumentation.runOnMainSync {
            val host = Stage.values().flatMap { ActivityLifecycleMonitorRegistry.getInstance().getActivitiesInStage(it) }
                .filterIsInstance<MainActivity>().firstOrNull() ?: throw AssertionError("MainActivity missing")
            platform = MainActivity::class.java.getDeclaredField("inputPlatform").apply { isAccessible = true }.get(host) as InputPlatform
        }
        return platform!!
    }
    private fun invoke(method: String, args: Map<String, Any?>): Reply {
        val reply = Reply(); val platform = bridge()
        instrumentation.runOnMainSync { platform.onMethodCall(MethodCall(method, args), reply) }
        return reply
    }
    private fun start(limit: Int = 20) {
        val id = java.util.UUID.randomUUID().toString(); batchID = id
        pending = invoke("acquireMany", mapOf("batch" to id, "kind" to "files", "limit" to limit))
        val roots = device.wait(Until.findObject(By.desc("Show roots")), 10_000)
            ?: device.findObject(By.desc("Show navigation drawer"))
        roots?.click()
        // DocumentsUI replaces its drawer accessibility nodes during the
        // opening animation. Resolve again after a stale node; never retry the
        // native acquisition or change selected media to repair observation.
        val rootSelector = By.res("android:id/title").text("Converter test media")
            .hasAncestor(By.res("com.google.android.documentsui:id/roots_list"))
        repeat(8) {
            if (!device.hasObject(By.res("com.google.android.documentsui:id/roots_list")) &&
                device.hasObject(By.text("01 Local video.mp4"))) return
            device.waitForIdle(1000)
            val provider = device.wait(Until.findObject(rootSelector), 1500)
            try { provider?.click() } catch (_: StaleObjectException) { /* Resolve current drawer below. */ }
            if (device.wait(Until.gone(By.res("com.google.android.documentsui:id/roots_list")), 1500) &&
                device.wait(Until.hasObject(By.text("01 Local video.mp4")), 1500)) return
        }
        throw AssertionError("Synthetic provider root could not be opened")
    }
    private fun file(name: String): UiObject2 {
        repeat(10) {
            device.findObject(By.text(name))?.let { return it }
            device.findObject(By.res("com.google.android.documentsui:id/dir_list"))?.scroll(Direction.DOWN, .5f)
        }
        val directory = File(context.getExternalFilesDir(null), "phase2-batch-actions").apply { mkdirs() }
        device.dumpWindowHierarchy(File(directory, "missing-file.xml"))
        device.takeScreenshot(File(directory, "missing-file.png"))
        throw AssertionError("Missing unique synthetic file: $name")
    }
    private fun select(vararg names: String) {
        file(names.first()).longClick()
        for (name in names.drop(1)) file(name).click()
        val done = device.findObject(By.res("com.google.android.documentsui:id/action_menu_select"))
            ?: device.findObject(By.text("Open")) ?: device.findObject(By.text("Select"))
            ?: device.findObject(By.text("OPEN")) ?: device.findObject(By.text("SELECT"))
            ?: throw AssertionError("System picker multi-selection confirmation missing")
        done.click()
    }
    @Suppress("UNCHECKED_CAST")
    private fun result(): Map<String, Any?> {
        val reply = pending!!
        assertTrue("Native batch did not drain", reply.done.await(45, TimeUnit.SECONDS))
        assertNull("Native batch error", reply.error)
        return reply.value as Map<String, Any?>
    }
    private fun validateReceipt(attempt: String) {
        val directory = File(context.filesDir, "inputs/import-$attempt")
        val source = File(directory, "source.media")
        val receipt = JSONObject(File(directory, "input.json").readText())
        assertEquals(attempt, receipt.getString("attempt"))
        assertEquals("files", receipt.getString("kind"))
        assertEquals(source.length(), receipt.getLong("bytes"))
        assertEquals(hash(source.readBytes()), receipt.getString("sha256"))
        val expected = context.assets.open("flutter_assets/assets/fixtures/landscape.mp4").use { hash(it.readBytes()) }
        assertEquals(expected, hash(source.readBytes()))
        assertEquals(expected, hash(File(context.cacheDir, "input-provider-fixture.mp4").readBytes()))
    }
    private fun await(label: String, condition: () -> Boolean) {
        val end = System.currentTimeMillis() + 30_000
        while (System.currentTimeMillis() < end) { if (condition()) return; Thread.sleep(50) }
        throw AssertionError("Timed out: $label")
    }

    @Test fun realFilesSelectionReportsEachSuccessAndFailureWithoutRollback() {
        val before = opens(); start()
        select("01 Local video.mp4", "04 Access revoked.mp4", "05 Unavailable.mp4")
        val result = result()
        @Suppress("UNCHECKED_CAST") val rows = result["entries"] as List<Map<String, Any?>>
        assertEquals(3, rows.size)
        assertEquals(listOf(0, 1, 2), rows.map { it["index"] })
        assertEquals(1, rows.count { it["status"] == "staged" })
        assertEquals(2, rows.count { it["status"] == "failed" })
        validateReceipt(rows.single { it["status"] == "staged" }["attempt"] as String)
        assertEquals(false, result["canceled"])
        assertEquals(before + 3, opens())
    }
    @Test fun cancellationRetainsEarlierCommitAndNeverOpensRemainingSources() {
        val before = opens()
        val receiptsBefore = File(context.filesDir, "inputs").listFiles().orEmpty().map { it.name }.toSet()
        start(); select("01 Local video.mp4", "03 Slow stream.mp4", "04 Access revoked.mp4")
        await("first commit and second provider read") {
            opens() == before + 2 && File(context.filesDir, "inputs").listFiles().orEmpty()
                .any { it.name.startsWith("import-") && it.name !in receiptsBefore }
        }
        val cancel = invoke("cancelInput", mapOf("attempt" to batchID))
        assertTrue(cancel.done.await(30, TimeUnit.SECONDS)); assertNull(cancel.error)
        val result = result()
        @Suppress("UNCHECKED_CAST") val rows = result["entries"] as List<Map<String, Any?>>
        assertEquals(3, rows.size)
        assertEquals("staged", rows.first()["status"])
        validateReceipt(rows.first()["attempt"] as String)
        assertTrue(rows.drop(1).all { it["status"] == "canceled" })
        assertEquals(true, result["canceled"])
        assertEquals("Canceled remaining source must not be opened", before + 2, opens())
    }
    @Test fun overLimitFilesSelectionRejectsBeforeAnyMediaRead() {
        val before = opens(); start(limit = 2)
        select("01 Local video.mp4", "04 Access revoked.mp4", "05 Unavailable.mp4")
        assertTrue(pending!!.done.await(30, TimeUnit.SECONDS))
        assertEquals("tooMany", pending!!.error)
        assertEquals(before, opens())
    }
}
