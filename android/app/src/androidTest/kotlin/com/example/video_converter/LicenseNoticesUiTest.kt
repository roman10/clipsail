package com.example.video_converter

import android.content.Intent
import android.os.SystemClock
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.UiObject2
import androidx.test.uiautomator.Until
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class LicenseNoticesUiTest {
    @Test
    fun nativeLicenseTermsAreVisible() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val device = UiDevice.getInstance(InstrumentationRegistry.getInstrumentation())
        val intent = context.packageManager.getLaunchIntentForPackage(context.packageName)!!
        context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK))
        fun reveal(text: String): UiObject2? {
            repeat(30) {
                val node = device.findObject(By.descContains(text)) ?: device.findObject(By.textContains(text))
                if (node != null) return node
                SystemClock.sleep(300)
                device.swipe(device.displayWidth / 2, device.displayHeight * 4 / 5,
                    device.displayWidth / 2, device.displayHeight / 3, 20)
            }
            return null
        }
        if (InstrumentationRegistry.getArguments().getString("clipsailProductUi") == "true") {
            val settings = device.wait(Until.findObject(By.descStartsWith("Settings")), 60000)
            assertNotNull("Product Settings tab missing", settings); settings!!.click()
            val help = device.wait(Until.findObject(By.descStartsWith("Help and support")), 30000)
            assertNotNull("Product Help route missing", help); help!!.click()
            val licenses = reveal("Open-source licenses")
            assertNotNull("Product license action missing", licenses); licenses!!.click()
        } else {
            assertNotNull("Licenses action missing", device.wait(Until.findObject(By.desc("Licenses")), 60000))
            val deadline = SystemClock.uptimeMillis() + 60000
            var opened = false
            while (SystemClock.uptimeMillis() < deadline) {
                val button = device.findObject(By.desc("Licenses"))
                if (button != null && button.isEnabled) { button.click(); opened = true; break }
                SystemClock.sleep(100)
            }
            assertTrue("Licenses action never enabled", opened)
        }
        // Wait for the asynchronous catalog before scrolling past its first row.
        val native = device.wait(Until.findObject(By.descContains("FFmpegKitNext native libraries")), 30000)
        assertNotNull("Native FFmpegKit attribution missing", native)
        native!!.click()
        assertNotNull("Native notice body did not load", device.wait(Until.findObject(By.descContains("Taner Sener")), 30000))
        assertNotNull("Full LGPL license heading missing", reveal("GNU LESSER GENERAL PUBLIC LICENSE"))
        assertNotNull("LGPL version 3 date missing", reveal("29 June 2007"))
    }
}
