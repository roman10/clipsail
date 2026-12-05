package com.example.video_converter

import android.content.Intent
import android.os.Process
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.*
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/** Host kills the real app at a live native hold; a crashed runner is expected,
 * never a passing JUnit result. Private bytes are checked by the host. */
@RunWith(AndroidJUnit4::class)
class StorageCrashUiTest {
    @Test fun armFullVolumeImportBoundary() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val device = UiDevice.getInstance(InstrumentationRegistry.getInstrumentation())
        val phase = InstrumentationRegistry.getArguments().getString("phase")!!
        require(phase in listOf("picker", "copy"))
        val control = File(context.cacheDir, "phase0-storage-harness")
        fun json(name: String) = JSONObject(File(control, "$name.json").readText())
        fun mark(name: String, value: JSONObject) {
            val file = File(control, "$name.json"); val temp = File(file.path + ".next")
            temp.outputStream().use { it.write(value.toString().toByteArray()); it.fd.sync() }
            android.system.Os.rename(temp.path, file.path)
        }
        fun status(text: String) = assertTrue(text, device.wait(Until.hasObject(By.desc(text)), 90_000))
        fun click(selector: BySelector) {
            repeat(5) {
                device.waitForIdle(500)
                val node = device.wait(Until.findObject(selector), 5_000)
                if (node != null) try { node.click(); return } catch (_: StaleObjectException) {}
            }
            throw AssertionError("Storage recovery picker unavailable: $selector")
        }
        context.startActivity(context.packageManager.getLaunchIntentForPackage(context.packageName)!!
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK))
        status("Ready for bounded volume")
        val bootstrap = json("bootstrap")
        assertEquals(Process.myPid(), bootstrap.getInt("pid"))
        mark("crash-ui-ready", JSONObject().put("pid", Process.myPid()).put("run", bootstrap.getString("run")))
        fun choose(operation: String, select: Boolean) {
            status("Choose storage input: $operation"); click(By.desc("Continue storage picker").enabled(true))
            val drawer = device.wait(Until.findObject(By.desc("Show roots")), 10_000)
                ?: device.wait(Until.findObject(By.desc("Show navigation drawer")), 5_000)
            assertNotNull(drawer); drawer!!.click()
            click(By.res("android:id/title").text("Converter test media")
                .hasAncestor(By.res("com.google.android.documentsui:id/roots_list")))
            if (select) {
                repeat(5) {
                    if (!device.wait(Until.hasObject(By.text("07 Recovery video.mp4")), 1_000))
                        device.swipe(device.displayWidth/2, device.displayHeight*3/4, device.displayWidth/2, device.displayHeight/3, 25)
                }
                click(By.text("07 Recovery video.mp4"))
            }
        }
        if (phase == "picker") choose("input-copy-baseline", true)
        choose("input-crash-$phase", phase == "copy")
        val plan = json("io-plan")
        assertEquals("input-crash-$phase", plan.getString("operation"))
        val marker = if (phase == "copy") File(control, "io-gate.json") else File(context.filesDir, "phase0-input-harness/gate.json")
        val deadline = android.os.SystemClock.elapsedRealtime()+15_000
        while (true) {
            val value = try { JSONObject(marker.readText()) } catch (_: Exception) { null }
            if (value?.optString("attempt") == plan.getString("attempt") && value.optBoolean("held")) break
            check(android.os.SystemClock.elapsedRealtime()<deadline) { "Native hold absent" }; Thread.sleep(25)
        }
        mark("crash-ui-armed", JSONObject().put("pid", Process.myPid()).put("run", bootstrap.getString("run"))
            .put("attempt", plan.getString("attempt")).put("phase", phase))
        java.util.concurrent.CountDownLatch(1).await(55, java.util.concurrent.TimeUnit.SECONDS)
        fail("Host missed full-volume app termination")
    }
}
