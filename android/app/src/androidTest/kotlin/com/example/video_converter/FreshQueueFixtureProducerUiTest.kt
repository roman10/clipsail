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

/** Creates only through ordinary Files/Review/Queue UI. Never seeds private
 * metadata or modifies media. All receipts below are observations, not admission.
 * Root independently captures/audits the closed idle fixture before its reuse.
 * No retry, cancellation, external save, cleanup, hold, or host-ACK protocol. */
@RunWith(AndroidJUnit4::class)
class FreshQueueFixtureProducerUiTest {
    private val runtimeReleased = false
    private val expectedProductSource = ""
    private val expectedAppAPK = ""
    private val expectedCompileIntent = ""
    private val expectedRootBindingSHA256 = ""
    private lateinit var device: UiDevice
    private lateinit var files: File
    private lateinit var evidence: File
    private lateinit var app: String
    private lateinit var run: String
    private lateinit var binding: JSONObject
    private var deadline = 0L
    private var sequence = 0
    private var imports = 0
    private var starts = 0
    private var stops = 0
    private var firstPercent = -1
    private var secondPercent = -1
    private fun fact(value: Boolean, message: String) { check(value) { message } }
    private fun digest(body: ByteArray) = MessageDigest.getInstance("SHA-256")
        .digest(body).joinToString("") { "%02x".format(it) }
    private fun owned(path: String): File {
        fact(!path.startsWith('/') && path.split('/').none { it.isBlank() || it == "." || it == ".." }, "Private relative path")
        var file = files
        for (part in path.split('/')) {
            file = File(file, part)
            fact(!Files.isSymbolicLink(file.toPath()), "No private symlink")
        }
        fact(file.canonicalPath.startsWith(files.canonicalPath + "/"), "Owned private descendant")
        return file
    }
    private fun sha(file: File): String {
        fact(file.isFile && !Files.isSymbolicLink(file.toPath()), "Regular body")
        val size = file.length(); val modified = file.lastModified()
        val hash = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buffer = ByteArray(65536)
            while (true) { val n = input.read(buffer); if (n < 0) break; hash.update(buffer, 0, n) }
        }
        fact(file.length() == size && file.lastModified() == modified, "Stable whole body read")
        return hash.digest().joinToString("") { "%02x".format(it) }
    }
    private fun read(path: String): JSONObject {
        val file = owned(path)
        fact(file.isFile && file.length() in 1..65536, "Bounded JSON")
        val bytes = file.inputStream().use { input ->
            val buffer = ByteArray(65537); var count = 0
            while (count < buffer.size) {
                val n = input.read(buffer, count, buffer.size - count)
                if (n < 0) break
                count += n
            }
            buffer.copyOf(count)
        }
        fact(bytes.size in 1..65536, "Complete bounded JSON")
        return JSONObject(bytes.toString(Charsets.UTF_8))
    }
    private fun save(name: String, body: JSONObject) {
        fact(name.matches(Regex("[a-zA-Z0-9-]+\\.json")), "Observation filename")
        Files.write(File(evidence, name).toPath(), body.toString(2).toByteArray(Charsets.UTF_8),
            StandardOpenOption.CREATE_NEW, StandardOpenOption.WRITE)
    }
    private fun capture(label: String) {
        if (!::evidence.isInitialized) return
        val name = "${sequence++}-$label-${SystemClock.elapsedRealtime()}"
        device.dumpWindowHierarchy(File(evidence, "$name.xml"))
        fact(device.takeScreenshot(File(evidence, "$name.png")), "Original screenshot retained")
    }
    private fun waitFor(label: String, timeout: Long = 20000, condition: () -> Boolean) {
        val until = minOf(deadline, SystemClock.elapsedRealtime() + timeout)
        while (SystemClock.elapsedRealtime() < until) {
            val ready = try { condition() } catch (_: StaleObjectException) { false }
            if (ready) return
            SystemClock.sleep(80)
        }
        capture("timeout"); throw AssertionError(label)
    }
    private fun nodes(pkg: String, label: String) =
        (device.findObjects(By.pkg(pkg).text(label)) + device.findObjects(By.pkg(pkg).desc(label)))
            .filter { it.visibleBounds.width() > 0 && it.visibleBounds.height() > 0 }
            .distinctBy { it.className + it.visibleBounds.toShortString() }
    private fun seek(label: String) {
        for (direction in listOf(Direction.DOWN, Direction.UP)) repeat(8) {
            fact(device.currentPackageName == app, "Normal product foreground")
            if (nodes(app, label).isNotEmpty()) return
            val scrolls = device.findObjects(By.pkg(app).scrollable(true))
            fact(scrolls.size == 1, "One current product scroll owner")
            scrolls.single().scroll(direction, .6f)
        }
        capture("unlocated"); throw AssertionError("Exact visible product label: $label")
    }
    private fun action(pkg: String, label: String): UiObject2 {
        val choices = nodes(pkg, label).mapNotNull { leaf ->
            var node: UiObject2? = leaf; var depth = 0
            while (node != null && !node.isClickable && depth++ < 4) node = node.parent
            node?.takeIf { it.applicationPackage == pkg && it.isClickable && it.isEnabled }
        }.distinctBy { it.visibleBounds.toShortString() }
        fact(choices.size == 1, "One enabled action owned by $pkg: $label")
        val out = choices.single(); val b = out.visibleBounds
        fact(b.left >= 0 && b.top >= 0 && b.right <= device.displayWidth && b.bottom <= device.displayHeight,
            "Action wholly visible")
        return out
    }
    private fun tap(label: String) { seek(label); action(app, label).click() }
    private fun stableSourceSelection(): UiObject2 {
        val label = "Select several files · Pro"
        var stableBounds: String? = null
        var stableSince = 0L
        var ready: UiObject2? = null
        waitFor("Actual Source selection enabled and wholly visible for 320ms", 20000) {
            val previousBounds = stableBounds; val previousSince = stableSince
            stableBounds = null; stableSince = 0L // A stale/absent sample breaks continuity.
            val choices = nodes(app, label).mapNotNull { leaf ->
                var node: UiObject2? = leaf; var depth = 0
                while (node != null && !node.isClickable && depth++ < 4) node = node.parent
                node?.takeIf { it.applicationPackage == app && it.isClickable && it.isEnabled }
            }.distinctBy { it.visibleBounds.toShortString() }
            fact(choices.size <= 1, "At most one exact Source multi-select action")
            val node = choices.singleOrNull()
            val bounds = node?.visibleBounds
            if (device.currentPackageName != app || bounds == null || bounds.width() <= 0 || bounds.height() <= 0 ||
                bounds.left < 0 || bounds.top < 0 || bounds.right > device.displayWidth || bounds.bottom > device.displayHeight) {
                stableBounds = null; stableSince = 0L; false
            } else {
                val key = bounds.toShortString(); val now = SystemClock.elapsedRealtime()
                stableBounds = key; stableSince = if (key == previousBounds) previousSince else now
                if (now - stableSince >= 320) { ready = node; true } else false
            }
        }
        val current = action(app, label)
        fact(current.visibleBounds.toShortString() == stableBounds, "Same stable Source selection immediately before one tap")
        fact(ready != null, "Actual Source readiness observed")
        return current
    }
    private fun stableLoadedPage(label: String) {
        var stableGeometry: String? = null
        var stableSince = 0L
        waitFor("Loaded $label page and its sole stable scroll owner", 20000) {
            val previousGeometry = stableGeometry; val previousSince = stableSince
            stableGeometry = null; stableSince = 0L
            val headings = nodes(app, label)
            fact(headings.size <= 1, "At most one exact loaded-page anchor: $label")
            val owners = device.findObjects(By.pkg(app).scrollable(true))
            val heading = headings.singleOrNull(); val owner = owners.singleOrNull()
            if (device.currentPackageName != app || heading == null || owner == null) false
            else {
                var ancestor: UiObject2? = heading; var depth = 0
                while (ancestor != null && !ancestor.isScrollable && depth++ < 16) ancestor = ancestor.parent
                val h = heading.visibleBounds; val b = owner.visibleBounds
                val linked = ancestor?.applicationPackage == app && ancestor?.visibleBounds == b
                if (!linked || !heading.isEnabled || h.width() <= 0 || h.height() <= 0 ||
                    b.width() <= 0 || b.height() <= 0 || b.left < 0 || b.top < 0 ||
                    b.right > device.displayWidth || b.bottom > device.displayHeight || !b.contains(h)) false
                else {
                    val key = h.toShortString() + ":" + b.toShortString(); val now = SystemClock.elapsedRealtime()
                    stableGeometry = key; stableSince = if (key == previousGeometry) previousSince else now
                    now - stableSince >= 320
                }
            }
        }
        // No scrolling until the exact new-page anchor and owner have settled.
    }
    private fun nativeFileRowNow(picker: String, name: String): UiObject2 {
        fact(device.currentPackageName == picker, "Current native file picker owner")
        val titles = device.findObjects(By.pkg(picker).res("android:id/title").text(name))
        fact(titles.size == 1, "One exact native file title: $name")
        val title = titles.single()
        var row: UiObject2? = title; var depth = 0
        while (row != null && row.resourceName != "$picker:id/item_root" && depth++ < 8) row = row.parent
        val item = requireNotNull(row) { "Bounded native title ancestry reaches exact item_root" }
        fact(item.resourceName == "$picker:id/item_root" && item.applicationPackage == picker &&
            item.isClickable && item.isEnabled, "Exact enabled clickable native document row")
        val rowTitles = item.findObjects(By.pkg(picker).res("android:id/title").text(name))
        fact(rowTitles.size == 1 && rowTitles.single().visibleBounds == title.visibleBounds,
            "Exact title belongs to this native document row")
        val matchingRows = device.findObjects(By.res(picker, "item_root")).filter {
            it.findObjects(By.pkg(picker).res("android:id/title").text(name)).size == 1
        }
        fact(matchingRows.size == 1 && matchingRows.single().visibleBounds == item.visibleBounds,
            "One item_root owns the exact native title; never preview_icon")
        val b = item.visibleBounds; val t = title.visibleBounds
        fact(b.width() > 0 && b.height() > 0 && t.width() > 0 && t.height() > 0 && b.contains(t) &&
            b.left >= 0 && b.top >= 0 && b.right <= device.displayWidth && b.bottom <= device.displayHeight,
            "Native document row and exact title wholly visible")
        return item
    }
    private fun nativeFileRow(picker: String, name: String): UiObject2 {
        var stableBounds: String? = null; var stableSince = 0L
        waitFor("Exact native document row stable for 320ms: $name", 20000) {
            val previousBounds = stableBounds; val previousSince = stableSince
            stableBounds = null; stableSince = 0L
            val titles = device.findObjects(By.pkg(picker).res("android:id/title").text(name))
            fact(titles.size <= 1, "At most one exact native document title")
            if (device.currentPackageName != picker || titles.isEmpty()) false
            else {
                val row = nativeFileRowNow(picker, name)
                val key = row.visibleBounds.toShortString() + ":" + titles.single().visibleBounds.toShortString()
                val now = SystemClock.elapsedRealtime()
                stableBounds = key; stableSince = if (key == previousBounds) previousSince else now
                now - stableSince >= 320
            }
        }
        val row = nativeFileRowNow(picker, name)
        val title = row.findObjects(By.pkg(picker).res("android:id/title").text(name)).single()
        fact(row.visibleBounds.toShortString() + ":" + title.visibleBounds.toShortString() == stableBounds,
            "Same stable native row immediately before one selection action")
        return row
    }
    private fun nativeSelectionConfirmation(picker: String): UiObject2 {
        var stableBounds: String? = null; var stableSince = 0L
        waitFor("Actual native multi-selection action ready and stable", 20000) {
            val previousBounds = stableBounds; val previousSince = stableSince
            stableBounds = null; stableSince = 0L
            val choices = device.findObjects(By.res(picker, "action_menu_select"))
            fact(choices.size <= 1, "At most one exact native selection confirmation")
            val item = choices.singleOrNull(); val b = item?.visibleBounds
            if (device.currentPackageName != picker || item == null || item.applicationPackage != picker ||
                !item.isEnabled || !item.isClickable || b == null || b.width() <= 0 || b.height() <= 0 ||
                b.left < 0 || b.top < 0 || b.right > device.displayWidth || b.bottom > device.displayHeight) false
            else {
                val key = b.toShortString(); val now = SystemClock.elapsedRealtime()
                stableBounds = key; stableSince = if (key == previousBounds) previousSince else now
                now - stableSince >= 320
            }
        }
        val item = device.findObjects(By.res(picker, "action_menu_select")).single()
        fact(item.applicationPackage == picker && item.isEnabled && item.isClickable &&
            item.visibleBounds.toShortString() == stableBounds, "Same current native multi-selection confirmation")
        return item
    }
    private fun jobIDs(waitForCommit: Boolean = false): Set<String> {
        val dir = owned("jobs")
        val until = SystemClock.elapsedRealtime() + 1000
        while (true) {
            if (!dir.exists()) return emptySet()
            fact(dir.isDirectory, "Jobs directory")
            val children = requireNotNull(dir.listFiles())
            fact(children.all { !Files.isSymbolicLink(it.toPath()) && it.isFile &&
                it.name.matches(Regex("[0-9]{16}-[a-f0-9]{16}\\.json(?:\\.tmp)?")) },
                "Only current committed metadata or recognized in-flight atomic job temporary")
            val pending = children.any { it.name.endsWith(".json.tmp") }
            if (!pending) return children.map { it.name.removeSuffix(".json") }.toSet()
            fact(waitForCommit && SystemClock.elapsedRealtime() < until,
                "No unsettled metadata in initial/final fixture; live commit wait is bounded")
            SystemClock.sleep(10) // Read-only resample; never modifies or deletes a pending file.
        }
    }
    private fun members(q: JSONObject): List<Pair<String, String>> {
        val array = q.getJSONArray("members")
        fact(array.length() == 2, "Exactly two Queue members")
        val result = (0 until 2).map { val m = array.getJSONObject(it); m.getString("jobId") to m.getString("state") }
        fact(result.map { it.first }.toSet().size == 2 && result.map { it.first }.toSet() == jobIDs(true), "Same two Queue job owners")
        return result
    }
    private fun job(id: String) = read("jobs/$id.json")
    private fun noExport(j: JSONObject) {
        fact(j.getString("exportState") == "none" && j.isNull("exportAttemptId"), "No export attempt")
    }
    private fun sourceJoin(j: JSONObject, expected: JSONObject): Map<String, String> {
        noExport(j)
        val path = j.getString("inputPath"); val source = owned(path)
        fact(source.length() == expected.getLong("bytes") && sha(source) == expected.getString("sha256") &&
            j.getLong("sourceBytes") == source.length() && j.getString("sourceSha256") == expected.getString("sha256"), "Root-seeded source/import/job whole body join")
        fact(source.parentFile!!.name.startsWith("import-") && source.parentFile!!.name.length > "import-".length, "Committed input directory has exact import- prefix")
        val receiptPath = path.substringBeforeLast('/') + "/input.json"; val receipt = read(receiptPath)
        fact(receipt.getInt("schemaVersion") == 1 && receipt.getString("attempt") == source.parentFile!!.name.removePrefix("import-") &&
            receipt.getString("file") == source.name && receipt.getLong("bytes") == source.length() &&
            receipt.getString("sha256") == expected.getString("sha256"), "Actual committed import receipt")
        return mapOf(path to sha(source), receiptPath to sha(owned(receiptPath)))
    }
    private fun progress(): Int? {
        val pattern = Pattern.compile("(?:[0-9]{1,2}|100)%")
        val values = (device.findObjects(By.pkg(app).desc(pattern)) + device.findObjects(By.pkg(app).text(pattern)))
            .filter { !it.visibleBounds.isEmpty }.mapNotNull { (it.contentDescription ?: it.text)?.removeSuffix("%")?.toIntOrNull() }.toSet()
        fact(values.size <= 1, "One current real Now percentage")
        return values.singleOrNull()
    }
    private fun marker(stage: String, details: JSONObject = JSONObject()) {
        save("${sequence++}-$stage.json", JSONObject().put("version", 1).put("caseRun", run).put("stage", stage)
            .put("productSource", expectedProductSource).put("rootBindingSHA256", expectedRootBindingSHA256)
            .put("imports", imports).put("starts", starts).put("stopAfterCurrentTaps", stops)
            .put("firstPercent", firstPercent).put("secondPercent", secondPercent)
            .put("elapsedRealtimeMs", SystemClock.elapsedRealtime()).put("details", details)
            .put("runtimeQualified", false).put("independentHostAuditRequired", true))
    }
    @Test fun createFreshProductQueueFixture() {
        fact(runtimeReleased, "Default-disabled; actual Root source/build/binary/device review required")
        fact(expectedProductSource.matches(Regex("[a-f0-9]{40}")) &&
            listOf(expectedAppAPK, expectedCompileIntent, expectedRootBindingSHA256).all { it.matches(Regex("[a-f0-9]{64}")) }, "Unresolved pins before target access")
        val args = InstrumentationRegistry.getArguments()
        fact(args.getString("freshQueueProducerPermit") == "root-reviewed-fresh-queue-producer-v1" &&
            args.getString("freshQueueProducerCompileIntentSHA256") == expectedCompileIntent, "Exact permit/compile intent")
        val raw = requireNotNull(args.getString("freshQueueProducerRootBinding"))
        fact(raw.toByteArray(Charsets.UTF_8).size in 1..16384 && digest(raw.toByteArray(Charsets.UTF_8)) == expectedRootBindingSHA256, "Exact bounded Root binding")
        binding = JSONObject(raw); run = binding.getString("caseRun")
        fact(run.matches(Regex("[a-f0-9]{32}")) && binding.getInt("version") == 1 &&
            binding.getBoolean("ownedFreshDevice") && binding.getBoolean("noPriorAppData") &&
            binding.getString("productSource") == expectedProductSource &&
            binding.getString("entryPoint") == "lib/main.dart" && binding.getString("admissionMode") == "debug-internal-pro" &&
            binding.getString("emptyBaselineProofSHA256").matches(Regex("[a-f0-9]{64}")) &&
            binding.getString("seedInventoryProofSHA256").matches(Regex("[a-f0-9]{64}")), "Actual Root empty-device/seed source authority")
        val seeds = binding.getJSONArray("sources")
        fact(seeds.length() == 2, "Two owned synthetic source authorities")
        for (i in 0..1) {
            val seed = seeds.getJSONObject(i)
            fact(seed.getString("name").matches(Regex("queue-$run-[ab]\\.mp4")) && seed.getLong("bytes") in 1..500000000L &&
                seed.getString("sha256").matches(Regex("[a-f0-9]{64}")), "Bounded uniquely owned Downloads source")
        }
        fact(seeds.getJSONObject(0).getString("name") != seeds.getJSONObject(1).getString("name") &&
            seeds.getJSONObject(0).getString("sha256") != seeds.getJSONObject(1).getString("sha256"), "Distinct source identities/order")
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        app = context.packageName
        fact(app == binding.getString("appPackage") && (context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0 &&
            sha(File(context.applicationInfo.sourceDir)) == expectedAppAPK && Build.FINGERPRINT == binding.getString("deviceFingerprint") &&
            Settings.Secure.getString(context.contentResolver, Settings.Secure.ANDROID_ID) == binding.getString("androidID"), "Actual current APK and owned empty device")
        files = context.filesDir.canonicalFile
        fact(jobIDs().isEmpty(), "Zero prior jobs before any fixture mutation")
        for (path in listOf("inputs", "results", "queue", "exports")) {
            val dir = owned(path)
            fact(!dir.exists() || dir.isDirectory && dir.listFiles()?.isEmpty() == true, "No prior $path state")
        }
        device = UiDevice.getInstance(InstrumentationRegistry.getInstrumentation())
        // Target-owned external observations stay outside the private job tree.
        evidence = File(requireNotNull(context.getExternalFilesDir(null)), "fresh-queue-producer/$run")
        fact(!evidence.exists() && evidence.mkdirs(), "Exclusive TEST observation namespace")
        deadline = SystemClock.elapsedRealtime() + 600000
        val config = Configurator.getInstance(); val previousIdle = config.waitForIdleTimeout
        try {
            config.setWaitForIdleTimeout(0)
            val launch = requireNotNull(context.packageManager.getLaunchIntentForPackage(app))
            fact(launch.component?.className == "com.example.video_converter.MainActivity", "Ordinary main Activity")
            context.startActivity(launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            waitFor("Normal app foreground") { device.currentPackageName == app }
            marker("emptyBeforeImport"); capture("emptyBeforeImport")
            tap("Convert to MP4\nPlays on almost any device")
            stableSourceSelection().click(); imports++
            val picker = binding.getString("pickerPackage")
            fact(picker in setOf("com.google.android.documentsui", "com.android.documentsui"), "Explicit native DocumentsUI owner")
            waitFor("Actual Files multi-picker") { device.currentPackageName == picker }
            // UI ancestry only: Root actual hierarchy review must confirm these native IDs.
            val roots = device.findObjects(By.pkg(picker).desc("Show roots"))
            fact(roots.size == 1 && roots.single().isEnabled, "Exact Show roots action")
            roots.single().click()
            waitFor("Downloads root") { device.findObjects(By.res(picker, "roots_list")).size == 1 }
            val list = device.findObjects(By.res(picker, "roots_list")).single()
            val downloads = list.findObjects(By.text("Downloads"))
            fact(downloads.size == 1, "Unique actual Downloads root")
            action(picker, "Downloads").click()
            val names = (0..1).map { seeds.getJSONObject(it).getString("name") }
            waitFor("Both exact uniquely seeded file rows") { names.all { nodes(picker, it).size == 1 } }
            fact(device.findObjects(By.res(picker, "action_menu_select")).isEmpty(),
                "Native multi-selection action absent before the single long-click")
            val first = nativeFileRow(picker, names[0]); first.longClick() // One real multi-selection entry.
            nativeSelectionConfirmation(picker) // Observe actual selection-mode entry; do not confirm yet.
            nativeFileRow(picker, names[1]).click()
            nativeSelectionConfirmation(picker).click()
            waitFor("Two committed private imports", 120000) { device.currentPackageName == app && nodes(app, "2 selected files").isNotEmpty() }
            fact(jobIDs().isEmpty(), "Import never started or created a job")
            tap("Continue"); stableLoadedPage("Review every file."); seek("Add 2 to queue")
            marker("reviewedTwoImports"); capture("reviewedTwoImports")
            tap("Add 2 to queue")
            waitFor("Exactly two genuine ready jobs") { jobIDs(true).size == 2 }
            stableLoadedPage("2 waiting")
            val q0 = read("queue/queue.json"); val ordered = members(q0).map { it.first }
            fact(members(q0).all { it.second == "waiting" } && !q0.getBoolean("stopAfterCurrent"), "Two waiting ordinary Queue members")
            val sources = mutableMapOf<String, String>()
            val originalReady = ordered.map { job(it) }
            for (i in 0..1) {
                val j = originalReady[i]
                fact(j.getInt("schemaVersion") == 2 && j.getString("state") == "ready" && j.getInt("runCount") == 0 && j.getInt("encodeAttempts") == 0,
                    "Product-created never-started ready jobs")
                sources.putAll(sourceJoin(j, seeds.getJSONObject(i)))
            }
            fact(originalReady[0].getString("inputPath") != originalReady[1].getString("inputPath"), "Two distinct private imports")
            val waitingSHA = sha(owned("jobs/${ordered[1]}.json"))
            marker("twoReadyBeforeStart", JSONObject().put("queue", q0)); capture("twoReadyBeforeStart")
            tap("Start queue"); starts++
            fun processing(): Boolean {
                val q = read("queue/queue.json"); val j = job(ordered[0]); noExport(j)
                fact(q.getString("id") == q0.getString("id") && members(q).map { it.first } == ordered &&
                    members(q)[1].second == "waiting" && sha(owned("jobs/${ordered[1]}.json")) == waitingSHA, "Second job never started or mutated")
                return j.getString("state") == "processing" && j.getInt("runCount") == 1 &&
                    j.getInt("encodeAttempts") in 0..1 && members(q)[0].second == "running" && !q.getBoolean("stopAfterCurrent")
            }
            waitFor("Actual first native processing", 30000) { processing() }
            seek("Stop after current file")
            waitFor("First actual native percentage", 30000) { fact(processing(), "First must remain processing"); val p = progress(); if (p != null && p in 1..98) { firstPercent = p; true } else false }
            waitFor("Advancing first native percentage", 30000) { fact(processing(), "First must remain processing"); val p = progress(); if (p != null && p > firstPercent && p < 100) { secondPercent = p; true } else false }
            marker("advancingBeforeStop") // No PNG/idle delay in the short remaining first encode window.
            fact(processing(), "Still processing before the single Stop-after-current action")
            val stop = action(app, "Stop after current file")
            fact(stop.isCheckable && !stop.isChecked, "Actual unselected Stop-after-current switch")
            stop.click(); stops++
            waitFor("Stop-after-current persisted") { read("queue/queue.json").getBoolean("stopAfterCurrent") }
            marker("stopAfterCurrentCommitted"); capture("stopAfterCurrentCommitted")
            waitFor("First genuinely completed; second waiting", 480000) {
                val q = read("queue/queue.json")
                fact(q.getString("id") == q0.getString("id") && q.getBoolean("stopAfterCurrent") &&
                    members(q).map { it.first } == ordered && members(q)[1].second == "waiting" &&
                    sha(owned("jobs/${ordered[1]}.json")) == waitingSHA, "Same paused Queue and byte-identical never-started second")
                val firstJob = job(ordered[0]); noExport(firstJob)
                fact(firstJob.getString("state") !in listOf("failed", "interrupted", "canceled"), "Actual encode failure retained, no retry")
                firstJob.getString("state") == "completed" && members(q)[0].second == "completed"
            }
            val done = job(ordered[0]); val result = done.getString("resultPath")
            fact(done.getInt("runCount") == 1 && done.getInt("encodeAttempts") == 1 && result.startsWith("results/${ordered[0]}/") && result.endsWith(".mp4") &&
                owned(result).length() == done.getLong("resultBytes") && sha(owned(result)) == done.getString("resultSha256"), "One real completed result/body")
            val receiptPath = result.substringBeforeLast('/') + "/artifact.json"; val receipt = read(receiptPath)
            fact(receipt.getInt("schemaVersion") == 1 && receipt.optString("disposition", "completed") == "completed" &&
                receipt.getString("file") == owned(result).name && receipt.getLong("bytes") == done.getLong("resultBytes") &&
                receipt.getString("sha256") == done.getString("resultSha256") && receipt.getString("sourceSha256") == done.getString("sourceSha256") &&
                receipt.getLong("sourceBytes") == done.getLong("sourceBytes"), "Committed actual result receipt joins")
            for ((path, hash) in sources) fact(sha(owned(path)) == hash, "Both imported originals/receipts unchanged")
            sources["jobs/${ordered[0]}.json"] = sha(owned("jobs/${ordered[0]}.json"))
            sources[result] = sha(owned(result)); sources[receiptPath] = sha(owned(receiptPath))
            fact(sources.size == 7 && imports == 1 && starts == 1 && stops == 1, "Exact seven preserved fixture bodies and action counts")
            seek("Continue queue") // Observe only; the separate journey owns Continue.
            fact(jobIDs() == ordered.toSet(), "Strict settled final jobs, no pending metadata")
            val observed = JSONObject().put("completedJobID", ordered[0]).put("readyJobID", ordered[1])
                .put("queue", read("queue/queue.json")).put("completedJob", done).put("readyJob", job(ordered[1]))
                .put("preservedFilesSHA256", JSONObject(sources)).put("readyJobSHA256", waitingSHA)
                .put("queueSHA256", sha(owned("queue/queue.json")))
            marker("fixtureObservedNeedsIndependentHostAudit", observed); capture("fixtureObservedNeedsIndependentHostAudit")
        } catch (error: Throwable) {
            try { capture("failure") } catch (captureError: Throwable) { error.addSuppressed(captureError) }
            try {
                save("failure.json", JSONObject().put("type", error.javaClass.simpleName).put("imports", imports).put("starts", starts).put("stops", stops).put("runtimeQualified", false))
            } catch (saveError: Throwable) { error.addSuppressed(saveError) }
            throw error
        } finally { config.setWaitForIdleTimeout(previousIdle) }
    }
}
