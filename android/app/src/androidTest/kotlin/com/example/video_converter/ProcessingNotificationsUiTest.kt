package com.example.video_converter

import java.util.regex.Pattern
import android.content.Intent
import android.os.Bundle
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.runner.lifecycle.ActivityLifecycleMonitorRegistry
import androidx.test.runner.lifecycle.Stage
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.UiObject2
import androidx.test.uiautomator.Until
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TestWatcher
import org.junit.runner.Description
import org.junit.runner.RunWith
import java.io.File
import android.graphics.Rect
import org.w3c.dom.Element
import javax.xml.parsers.DocumentBuilderFactory

/** Only the lifecycle harness on explicitly selected owned lab AVDs. */
@RunWith(AndroidJUnit4::class)
class ProcessingNotificationsUiTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context get() = instrumentation.targetContext
    private val device = UiDevice.getInstance(instrumentation)
    private val appLabel get() = context.applicationInfo.loadLabel(context.packageManager).toString()
    @get:Rule val evidence = object : TestWatcher() {
        override fun failed(error: Throwable, description: Description) {
            device.dumpWindowHierarchy(File(context.cacheDir, "notification-failure.xml"))
            device.takeScreenshot(File(context.cacheDir, "notification-failure.png"))
        }
    }
    private fun marker(value: String) = instrumentation.sendStatus(0, Bundle().apply { putString("stream", value + "\n") })
    private fun waitText(value: String, timeout: Long = 30_000): UiObject2 =
        device.wait(Until.findObject(By.desc(value)), timeout)
            ?: device.wait(Until.findObject(By.text(value)), 1_000)
            ?: throw AssertionError("Missing lab control: $value")
    private fun status(prefix: String) {
        assertTrue(device.wait(Until.hasObject(By.descStartsWith(prefix)), 20_000) || device.hasObject(By.textStartsWith(prefix)))
    }

    @Test fun notificationPolicyAndRealProcessing() {
        val scenario = InstrumentationRegistry.getArguments().getString("notificationScenario")!!
        assertTrue(scenario in setOf("allow-cancel", "deny-background", "blocked-background", "permission-recreate", "legacy-cancel", "legacy-background"))
        device.pressHome() // A previous failed drawer check may leave shade open.
        context.startActivity(context.packageManager.getLaunchIntentForPackage(context.packageName)!!
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK))
        waitText("Lifecycle lab ready", 60_000)
        val allow = By.res(Pattern.compile("(?:com[.]android|com[.]google[.]android)[.]permissioncontroller:id/permission_allow_button"))
        val deny = By.res(Pattern.compile("(?:com[.]android|com[.]google[.]android)[.]permissioncontroller:id/permission_deny_button"))
        assertFalse("Startup must not request notification permission", device.hasObject(allow))
        if (scenario.startsWith("legacy")) {
            status("Processing notifications are on.")
        } else {
            waitText("Allow notifications").click()
            if (scenario == "blocked-background") {
                assertFalse(device.wait(Until.hasObject(allow), 1_500))
                status("Processing notifications are off.")
                waitText("Notification settings").click()
                assertTrue(device.wait(Until.hasObject(By.pkg("com.android.settings")), 10_000))
                device.pressBack()
                waitText("Lifecycle lab ready")
                status("Processing notifications are off.")
            } else {
                assertTrue(device.wait(Until.hasObject(allow), 10_000))
                if (scenario == "permission-recreate") {
                    instrumentation.runOnMainSync {
                        val monitor = ActivityLifecycleMonitorRegistry.getInstance()
                        val activities = monitor.getActivitiesInStage(Stage.PAUSED) + monitor.getActivitiesInStage(Stage.RESUMED) + monitor.getActivitiesInStage(Stage.STOPPED)
                        val host = activities.filterIsInstance<MainActivity>().single()
                        host.recreate()
                    }
                }
                val decision = if (scenario == "deny-background") deny else allow
                device.wait(Until.findObject(decision), 10_000)!!.click()
                waitText("Lifecycle lab ready")
                status(if (scenario == "deny-background") "Processing notifications are off." else "Processing notifications are on.")
            }
        }
        marker("NOTIFICATION_READY_FOR_START")
        waitText("Start lifecycle conversion", 90_000).click()
        waitText("Lifecycle encoding", 60_000)
        marker("NOTIFICATION_NATIVE_ENCODING")
        if (scenario.endsWith("cancel")) {
            assertTrue(device.openNotification())
            assertTrue(device.wait(Until.hasObject(By.pkg("com.android.systemui").text(appLabel)), 10_000))
            var clicked = false
            for (attempt in 0..<4) {
                // UiDevice snapshots all interactive windows. The active-window
                // API can point beneath the shade; live UiObject2 references
                // become stale whenever real progress replaces the row.
                val snapshot = File(context.cacheDir, "notification-current.xml")
                device.dumpWindowHierarchy(snapshot)
                val doc = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(snapshot)
                val all = doc.getElementsByTagName("node")
                var expand: Rect? = null
                for (index in 0 until all.length) {
                    val title = all.item(index) as Element
                    if (title.getAttribute("text") != appLabel) continue
                    var parent = title.parentNode as? Element
                    for (level in 0..<10) {
                        val node = parent ?: break
                        if (node.tagName != "node" || node.getAttribute("resource-id").contains("notification_stack_scroller") ||
                            node.getAttribute("class").contains("NotificationStackScrollLayout")) break
                        val descendants = node.getElementsByTagName("node")
                        for (child in 0 until descendants.length) {
                            val item = descendants.item(child) as Element
                            val values = Regex("-?\\d+").findAll(item.getAttribute("bounds")).map { it.value.toInt() }.toList()
                            if (values.size != 4) continue
                            val bounds = Rect(values[0], values[1], values[2], values[3])
                            if (bounds.isEmpty || !Rect.intersects(bounds, Rect(0, 0, device.displayWidth, device.displayHeight))) continue
                            if (item.getAttribute("text").equals("Cancel", ignoreCase = true) && item.getAttribute("clickable") == "true") {
                                assertTrue(device.click(bounds.centerX(), bounds.centerY()))
                                clicked = true; break
                            }
                            if (expand == null && item.getAttribute("resource-id") == "android:id/expand_button" &&
                                item.getAttribute("content-desc").equals("Expand", ignoreCase = true)) expand = bounds
                        }
                        if (clicked) break
                        parent = node.parentNode as? Element
                    }
                    if (clicked) break
                }
                if (clicked) break
                if (expand != null) device.click(expand.centerX(), expand.centerY())
            }
            assertTrue("Exact processing notification has no usable Cancel", clicked)
            marker("NOTIFICATION_CANCEL_TAPPED")
            device.pressBack()
            context.startActivity(context.packageManager.getLaunchIntentForPackage(context.packageName)!!.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        } else {
            device.pressHome()
            if (scenario == "deny-background" || scenario == "blocked-background") {
                assertTrue(device.openNotification())
                assertFalse("Denied notifications must stay out of the drawer", device.wait(Until.hasObject(By.text(appLabel)), 1_500))
                device.pressBack(); device.pressHome()
            }
            marker("NOTIFICATION_HOME")
        }
        waitText("Lifecycle lab finished", 120_000)
    }
}
