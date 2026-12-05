package com.example.video_converter

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.provider.DocumentsContract
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.runner.lifecycle.ActivityLifecycleMonitorRegistry
import androidx.test.runner.lifecycle.Stage
import androidx.test.uiautomator.*
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Before
import org.junit.After
import org.junit.Test
import org.junit.Rule
import org.junit.rules.TestWatcher
import org.junit.runner.Description
import org.junit.runner.RunWith
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.ExecutorService

/** Real picker/recreation checks; stale callback injection is explicitly separate. */
@RunWith(AndroidJUnit4::class)
class PickerRecreationUiTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context get() = instrumentation.targetContext
    private val device = UiDevice.getInstance(instrumentation)
    private val files get() = context.filesDir
    @get:Rule val evidence = object : TestWatcher() {
        override fun failed(error: Throwable, description: Description) {
            val root = File(context.cacheDir, "picker-recreation").apply { mkdirs() }
            device.dumpWindowHierarchy(File(root, description.methodName + ".xml"))
            device.takeScreenshot(File(root, description.methodName + ".png"))
        }
    }
    @Before fun launch() {
        context.startActivity(context.packageManager.getLaunchIntentForPackage(context.packageName)!!
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK))
        button("Select media")
    }
    @After fun dismissPicker() {
        if (device.hasObject(By.pkg("com.google.android.documentsui")) || device.hasObject(By.pkg("com.android.documentsui"))) device.pressBack()
    }
    private fun await(reason: String, seconds: Int = 20, predicate: () -> Boolean) {
        val deadline = System.nanoTime() + seconds * 1_000_000_000L
        while (System.nanoTime() < deadline) {
            if (predicate()) return
            Thread.sleep(50)
        }
        throw AssertionError(reason)
    }
    private fun scroll(direction: Direction, fraction: Float) {
        try { device.findObject(By.scrollable(true))?.scroll(direction, fraction) }
        catch (_: StaleObjectException) { device.waitForIdle(1_000) }
    }
    private fun button(label: String): UiObject2 {
        scroll(Direction.UP, 1f)
        repeat(10) {
            val value = device.wait(Until.findObject(By.desc(label).enabled(true)), 1_000)
                ?: device.findObject(By.text(label).enabled(true))
            if (value != null) return value
            scroll(Direction.DOWN, .55f)
        }
        throw AssertionError("Missing action: $label")
    }
    private fun status(prefix: String) {
        repeat(10) {
            if (device.wait(Until.hasObject(By.descStartsWith(prefix)), 2_000) || device.hasObject(By.textStartsWith(prefix))) return
            scroll(Direction.DOWN, .45f)
        }
        throw AssertionError("Missing status: $prefix")
    }
    private fun click(selector: BySelector) {
        repeat(5) {
            device.waitForIdle(1_000)
            val value = device.wait(Until.findObject(selector), 5_000)
            if (value != null) try { value.click(); return } catch (_: StaleObjectException) {}
        }
        throw AssertionError("Missing picker item: $selector")
    }
    private fun picker() {
        assertTrue(device.wait(Until.hasObject(By.pkg("com.google.android.documentsui")), 10_000) || device.hasObject(By.pkg("com.android.documentsui")))
    }
    private fun selectLocal() {
        val roots = device.findObject(By.desc("Show roots")) ?: device.findObject(By.desc("Show navigation drawer"))
        roots?.click()
        click(By.res("android:id/title").text("Converter test media").hasAncestor(By.res(java.util.regex.Pattern.compile("(?:com[.]android|com[.]google[.]android)[.]documentsui:id/roots_list"))))
        click(By.text("01 Local video.mp4"))
    }
    private fun host(): MainActivity {
        var result: MainActivity? = null
        instrumentation.runOnMainSync {
            result = Stage.values().flatMap { ActivityLifecycleMonitorRegistry.getInstance().getActivitiesInStage(it) }
                .filterIsInstance<MainActivity>().filter { !it.isDestroyed }.single()
        }
        return result!!
    }
    private fun recreate(type: Class<out Activity>): Activity {
        var previous: Activity? = null
        instrumentation.runOnMainSync {
            previous = Stage.values().flatMap { ActivityLifecycleMonitorRegistry.getInstance().getActivitiesInStage(it) }
                .filter { type.isInstance(it) && !it.isDestroyed }.single()
            previous!!.recreate()
        }
        await("Activity was not recreated") {
            var replaced = false
            instrumentation.runOnMainSync {
                replaced = Stage.values().flatMap { ActivityLifecycleMonitorRegistry.getInstance().getActivitiesInStage(it) }
                    .any { type.isInstance(it) && it !== previous && !it.isDestroyed }
            }
            replaced
        }
        return previous!!
    }
    private fun attempts() = File(files, "input-attempts").listFiles().orEmpty().filter { it.extension == "json" }.map { it.nameWithoutExtension }.toSet()
    private fun record(id: String) = JSONObject(File(files, "input-attempts/$id.json").readText())
    private fun openImport(): String {
        val before = attempts(); button("Select media").click(); picker()
        await("No unique new import attempt") { (attempts() - before).size == 1 }
        return (attempts() - before).single()
    }
    private fun fingerprints(): Map<String,String> = File(files, "inputs").listFiles().orEmpty().filter { it.name.startsWith("import-") }
        .associate { it.name to sha(File(it,"source.media").readBytes()) }
    private fun sha(bytes: ByteArray) = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
    private fun opens() = File(files,"input-provider-opens.txt").takeIf { it.exists() }?.readText()?.toInt() ?: 0
    private fun noPartial() = assertFalse(File(files,"inputs").listFiles().orEmpty().any { it.name.startsWith("pending-import-") })
    private fun exactNewImport(before: Map<String,String>) {
        status("Imported copy verified and inspected.")
        val after = fingerprints()
        assertEquals(1,(after.keys - before.keys).size)
        for ((key,value) in before) assertEquals(value,after[key])
        val expected = sha(context.assets.open("flutter_assets/assets/fixtures/landscape.mp4").use { it.readBytes() })
        assertEquals(expected,after.getValue((after.keys-before.keys).single())); noPartial()
    }
    @Test fun recreatedImportProxyDeliversOnlyItsOriginalAttempt() {
        val before = fingerprints(); val id = openImport()
        recreate(ImportPickerActivity::class.java); picker(); selectLocal(); exactNewImport(before)
        assertEquals("staged",record(id).getString("phase"))
    }
    @Test fun recreatedHostDiscardsOldImportThenAllowsFreshSelection() {
        val before = fingerprints(); val count = opens(); val id = openImport()
        recreate(MainActivity::class.java); picker(); selectLocal()
        button("Select media")
        await("Old import did not stop") { record(id).getString("phase") in listOf("canceled","interrupted") }
        assertEquals(count,opens()); assertEquals(before,fingerprints()); noPartial()
        openImport(); selectLocal(); exactNewImport(before)
    }
    @Test fun injectedOldImportCallbackCannotFillNewAttempt() {
        val before = fingerprints(); val old = openImport(); device.pressBack(); status("Import canceled.")
        val current = openImport(); val count = opens()
        val uri = DocumentsContract.buildDocumentUri(context.packageName+".input-fixtures","local")
        deliver(62002, Intent().setData(uri).putExtra("attempt",old))
        val platform = inputPlatform()
        drain(platform)
        assertEquals("choosing",record(current).getString("phase")); assertEquals(count,opens())
        assertEquals(before,fingerprints()); selectLocal(); exactNewImport(before)
    }
    private fun deliver(code: Int, data: Intent) {
        instrumentation.runOnMainSync {
            MainActivity::class.java.getDeclaredMethod("onActivityResult", Int::class.javaPrimitiveType,
                Int::class.javaPrimitiveType, Intent::class.java).apply { isAccessible=true }
                .invoke(hostOnMain(), code, Activity.RESULT_OK, data)
        }
    }
    private fun saveLocal() {
        (device.findObject(By.desc("Show roots")) ?: device.findObject(By.desc("Show navigation drawer")))?.click()
        click(By.res("android:id/title").text("Downloads").hasAncestor(By.res(java.util.regex.Pattern.compile("(?:com[.]android|com[.]google[.]android)[.]documentsui:id/roots_list"))))
        click(By.text("SAVE").enabled(true))
    }
    private fun hostOnMain() = Stage.values().flatMap { ActivityLifecycleMonitorRegistry.getInstance().getActivitiesInStage(it) }
        .filterIsInstance<MainActivity>().filter { !it.isDestroyed }.single()
    private fun mediaPlatform(): MediaPlatform = MainActivity::class.java.getDeclaredField("mediaPlatform").apply { isAccessible=true }.get(host()) as MediaPlatform
    private fun inputPlatform(): InputPlatform = MainActivity::class.java.getDeclaredField("inputPlatform").apply { isAccessible=true }.get(host()) as InputPlatform
    private fun drain(platform: Any) {
        val field = platform.javaClass.getDeclaredField("worker").apply { isAccessible=true }
        (field.get(platform) as ExecutorService).submit {}.get(5,java.util.concurrent.TimeUnit.SECONDS)
        instrumentation.waitForIdleSync()
    }
    private class Reply : MethodChannel.Result {
        @Volatile var count=0
        @Volatile var value: Any?=null
        @Volatile var error: String?=null
        override fun success(result: Any?) { value=result; count++ }
        override fun error(code:String, message:String?, details:Any?) { error=code; count++ }
        override fun notImplemented() { error="notImplemented"; count++ }
    }
    private fun native(platform: MediaPlatform, method: String, args: Map<String,Any>): Reply {
        val reply=Reply()
        instrumentation.runOnMainSync { platform.onMethodCall(MethodCall(method,args),reply) }
        return reply
    }
    private fun audio(): JSONObject {
        val old = File(files,"jobs").listFiles().orEmpty().map { it.name }.toSet()
        button("Generate test WAV").click(); button("MP3").click(); button("Convert audio").click(); status("Conversion passed:")
        val fresh = File(files,"jobs").listFiles().orEmpty().filter { it.extension=="json" && it.name !in old }.single()
        return JSONObject(fresh.readText()).also { assertEquals("completed",it.getString("state")) }
    }
    @Test fun injectedOldExportCallbackCannotCompleteNewPicker() {
        val job=audio(); val platform=mediaPlatform()
        val common=mapOf<String,Any>("path" to File(files,job.getString("resultPath")).path,"mime" to "audio/mpeg",
            "bytes" to job.getLong("resultBytes"),"sha256" to job.getString("resultSha256"))
        val old="picker-old-${System.nanoTime()}"
        val oldReply=native(platform,"chooseSave",common+mapOf("attempt" to old,"name" to "Converted-$old.mp3"))
        picker(); device.pressBack(); await("Old picker did not cancel") { oldReply.count==1 }; assertNull(oldReply.value)
        val current="picker-new-${System.nanoTime()}"
        val reply=native(platform,"chooseSave",common+mapOf("attempt" to current,"name" to "Converted-$current.mp3"))
        picker()
        val uri=DocumentsContract.buildDocumentUri(context.packageName+".input-fixtures","local")
        deliver(62001,Intent().setData(uri).putExtra("attempt",old))
        drain(platform)
        assertEquals("Stale export callback completed the newer picker",0,reply.count)
        assertEquals("prepared",JSONObject(File(files,"export-journal/$current.json").readText()).getString("phase"))
        saveLocal(); await("Current picker did not return") { reply.count==1 }
        assertNull(reply.error); assertTrue(reply.value is String)
        val copied=native(platform,"writeCopy",common+mapOf("attempt" to current,"destination" to reply.value!!))
        await("Current export did not finish") { copied.count==1 }; assertNull(copied.error)
        assertEquals("saved",(copied.value as Map<*,*>)["outcome"])
    }
    @Test fun recreatedExportProxyDeliversOnlyItsOriginalAttempt() {
        val job=audio(); val source=File(files,job.getString("resultPath")); val checksum=sha(source.readBytes())
        button("Save copy").click(); picker()
        val recordFile=File(files,"jobs/${job.getString("id")}.json")
        val attempt=JSONObject(recordFile.readText()).getString("exportAttemptId")
        recreate(ExportPickerActivity::class.java); picker(); saveLocal(); status("Saved copy verified.")
        val retained=JSONObject(recordFile.readText())
        assertEquals(attempt,retained.getString("exportAttemptId")); assertEquals("saved",retained.getString("exportState"))
        assertEquals(1,retained.getInt("runCount")); assertEquals(checksum,sha(source.readBytes()))
    }
    @Test fun recreatedHostJournalsLateExportWithoutAutomaticallyCopying() {
        val job=audio(); val source=File(files,job.getString("resultPath")); val original=sha(source.readBytes())
        button("Save copy").click(); picker()
        val durable=JSONObject(File(files,"jobs/${job.getString("id")}.json").readText())
        val attempt=durable.getString("exportAttemptId")
        recreate(MainActivity::class.java); picker(); saveLocal()
        val journal=File(files,"export-journal/$attempt.json")
        await("Late export reference was not journaled") { JSONObject(journal.readText()).getString("phase")=="selected" }
        button("Check saved copy")
        val retained=JSONObject(File(files,"jobs/${job.getString("id")}.json").readText())
        assertEquals("completed",retained.getString("state")); assertEquals("interrupted",retained.getString("exportState"))
        assertEquals(attempt,retained.getString("exportAttemptId")); assertEquals(1,retained.getInt("runCount"))
        val uri=android.net.Uri.parse(JSONObject(journal.readText()).getString("destination"))
        fun external() = context.contentResolver.openInputStream(uri)!!.use { it.readBytes() }
        assertEquals(0,external().size)
        button("Check saved copy").click(); status("The earlier copy is incomplete")
        assertEquals(0,external().size); assertEquals(original,sha(source.readBytes()))
        button("Save copy").click(); picker(); saveLocal(); status("Saved copy verified.")
        assertEquals(0,external().size); assertEquals(original,sha(source.readBytes()))
    }
}
