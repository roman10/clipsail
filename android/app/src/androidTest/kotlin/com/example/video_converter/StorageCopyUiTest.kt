package com.example.video_converter

import android.content.Intent
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.*
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

/** Host mounts bounded volumes only after this runner owns the live app. */
@RunWith(AndroidJUnit4::class)
class StorageCopyUiTest {
    @Test fun actualCopyFailuresAndExplicitRetries() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val device = UiDevice.getInstance(InstrumentationRegistry.getInstrumentation())
        context.startActivity(context.packageManager.getLaunchIntentForPackage(context.packageName)!!
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK))
        fun status(text: String) {
            assertTrue("Missing storage control: $text", device.wait(Until.hasObject(By.desc(text)), 120_000))
        }
        fun click(selector: BySelector) {
            repeat(5) {
                device.waitForIdle(500)
                val node = device.wait(Until.findObject(selector), 5_000)
                if (node != null) try { node.click(); return } catch (_: StaleObjectException) {}
            }
            throw AssertionError("Storage picker item unavailable: $selector")
        }
        status("Ready for bounded volume")
        java.io.File(context.cacheDir, "phase0-storage-harness/ui-ready.json").writeText("{\"pid\":${android.os.Process.myPid()}}")
        for (operation in listOf("input-copy-baseline", "export-copy-baseline", "input-copy-full", "export-copy-full", "input-copy-retry", "export-copy-retry")) {
            val importing = operation.startsWith("input")
            status("Choose storage ${if (importing) "input" else "destination"}: $operation")
            click(By.desc("Continue storage picker").enabled(true))
            val roots = device.wait(Until.findObject(By.desc("Show roots")), 10_000)
                ?: device.wait(Until.findObject(By.desc("Show navigation drawer")), 5_000)
            assertNotNull(roots); roots!!.click()
            click(By.res("android:id/title").text(if (importing) "Converter test media" else "Converter storage exports")
                .hasAncestor(By.res("com.google.android.documentsui:id/roots_list")))
            if (importing) {
                repeat(5) {
                    if (!device.wait(Until.hasObject(By.text("07 Recovery video.mp4")), 1_000))
                        device.swipe(device.displayWidth/2, device.displayHeight*3/4, device.displayWidth/2, device.displayHeight/3, 25)
                }
                click(By.text("07 Recovery video.mp4"))
            } else {
                click(By.text(java.util.regex.Pattern.compile("(?i)save")))
            }
        }
        status("Storage copy UI complete")
    }
}
