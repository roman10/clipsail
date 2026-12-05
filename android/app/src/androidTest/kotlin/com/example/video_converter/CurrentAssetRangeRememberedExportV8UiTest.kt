package com.example.video_converter

import android.content.Intent
import android.content.pm.ApplicationInfo
import android.graphics.Rect
import android.net.Uri
import android.os.SystemClock
import android.provider.DocumentsContract
import android.util.Log
import android.view.KeyEvent
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.*
import org.json.JSONObject
import org.junit.*
import org.junit.Assert.*
import org.junit.runner.RunWith
import java.io.File
import java.nio.file.Files
import java.security.MessageDigest

/** Controlled local DocumentsUI child-folder qualification. No import, encoding,
 * grant revocation, provider cleanup or viewer launch. Host owns all preservation,
 * five fresh ACKs, external-copy inspection and exact four-APK restoration. */
@RunWith(AndroidJUnit4::class)
class CurrentAssetRangeRememberedExportV8UiTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context get() = instrumentation.targetContext
    private val device = UiDevice.getInstance(instrumentation)
    private val runtimeReleased = false
    private val expectedAppAPK = "e7e19ecdffee4f3b98a8127bcb69ad5c0e28ef96174344ad0fb2fc70a34c2ca8"
    private val expectedUICompileIntent = ""
    private val source = "c5dfb2b2e034b7cbcb7930f3ff6ae076a5600d21"
    private lateinit var binding: JSONObject
    private lateinit var evidence: File
    private lateinit var run: String
    private lateinit var originalJob: JSONObject
    private lateinit var priorJobs: Map<String, String>
    private lateinit var priorJournals: Map<String, String>
    private lateinit var priorInputs: Set<String>
    private var firstAttempt = ""
    private var secondAttempt = ""
    private var tree = ""
    private var started = 0L
    private val stages = listOf("firstNameReviewed", "firstVerified", "reuseNameReviewed", "secondVerified", "filenameCanceled")
    private val preference get() = context.getSharedPreferences("verified-export-folder-v1", 0)
    private val jobID get() = binding.getString("jobID")
    private val resultSHA get() = binding.getString("resultSHA256")
    private val folder get() = "Phase2-Remembered-$run"
    private fun name(index: Int) = "Phase2-Remembered-$run-$index.mp4"
    private fun keys(j: JSONObject) = j.keys().asSequence().toSet()
    private fun hash(bytes: ByteArray) = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
    private fun hash(f: File): String {
        require(f.isFile && !Files.isSymbolicLink(f.toPath()))
        val d = MessageDigest.getInstance("SHA-256")
        f.inputStream().use { s -> val b = ByteArray(65536); while (true) { val n = s.read(b); if (n < 0) break; d.update(b, 0, n) } }
        return d.digest().joinToString("") { "%02x".format(it) }
    }
    private fun owned(path: String): File {
        require(!path.startsWith('/') && path.split('/').none { it.isBlank() || it == "." || it == ".." })
        var f = context.filesDir.canonicalFile
        for (part in path.split('/')) { f = File(f, part); require(!Files.isSymbolicLink(f.toPath())) }
        require(f.canonicalPath.startsWith(context.filesDir.canonicalPath + "/")); return f
    }
    private fun json(f: File): JSONObject { require(f.isFile && f.length() in 1..200000 && !Files.isSymbolicLink(f.toPath())); return JSONObject(f.readText()) }
    private fun job() = json(owned("jobs/$jobID.json"))
    private fun fileHashes(path: String) = owned(path).listFiles().orEmpty().filter { it.isFile }.associate { it.name to hash(it) }
    private fun inputs() = owned("inputs").listFiles().orEmpty().map { it.name }.toSet()
    private fun foreground(pkg: String = context.packageName) = check(device.currentPackageName == pkg) { "Unexpected foreground application" }
    private fun <T> observation(read: () -> T): T? = try { read() } catch (_: StaleObjectException) { null }
    private fun labels(pkg: String, text: String) = (device.findObjects(By.pkg(pkg).desc(text)) + device.findObjects(By.pkg(pkg).text(text)))
        .distinctBy { it.visibleBounds.toShortString() + it.className }.filter { it.isEnabled && it.visibleBounds.width() > 0 && it.visibleBounds.height() > 0 }
    private fun actionNodes(pkg: String, label: String): List<UiObject2> = labels(pkg, label).mapNotNull { leaf ->
        var node: UiObject2? = leaf
        var remaining = 4
        while (node != null && !node.isClickable && remaining-- > 0) node = node.parent
        node?.takeIf { it.isEnabled && it.isClickable && it.applicationPackage == pkg && it.visibleBounds.height() > 0 && it.visibleBounds.height() < device.displayHeight / 2 }
    }.distinctBy { it.visibleBounds.toShortString() }
    private fun visible(text: String) = labels(context.packageName, text).isNotEmpty()
    private fun await(message: String, timeout: Long = 30000, condition: () -> Boolean) {
        val end = SystemClock.elapsedRealtime() + timeout
        while (SystemClock.elapsedRealtime() < end) { if (observation(condition) == true) return; SystemClock.sleep(100) }
        capture("timeout"); throw AssertionError(message)
    }
    /** Queries may reacquire stale nodes. This method sends exactly ONE final tap. */
    private fun tap(pkg: String, label: String, scope: () -> Unit = {}) {
        var frame: Rect? = null; var since = 0L
        await("Unique stable action: $label") {
            foreground(pkg); scope()
            val nodes = actionNodes(pkg, label); check(nodes.size <= 1)
            val next = nodes.singleOrNull()?.visibleBounds
            if (next == null) { frame = null; since = 0; false } else {
                if (frame != next) { frame = Rect(next); since = SystemClock.elapsedRealtime() }
                SystemClock.elapsedRealtime() - since >= 400
            }
        }
        foreground(pkg); scope()
        val fresh = actionNodes(pkg, label); check(fresh.size == 1 && fresh.single().visibleBounds == frame)
        fresh.single().click() // Never retry an ambiguous/failed mutating tap.
    }
    private fun ownTap(label: String) {
        for (direction in listOf(Direction.DOWN, Direction.UP)) repeat(10) {
            foreground()
            if (observation { actionNodes(context.packageName, label).isNotEmpty() } == true) { tap(context.packageName, label); return }
            val scrolls = device.findObjects(By.pkg(context.packageName).scrollable(true)); check(scrolls.size <= 1)
            if (scrolls.size == 1) scrolls.single().scroll(direction, .35f)
            device.waitForIdle(300)
        }
        capture("missing-action"); error("No exact action: $label")
    }
    private fun see(label: String) {
        for (direction in listOf(Direction.DOWN, Direction.UP)) repeat(10) {
            foreground(); if (observation { visible(label) } == true) return
            val scrolls = device.findObjects(By.pkg(context.packageName).scrollable(true)); check(scrolls.size <= 1)
            if (scrolls.size == 1) scrolls.single().scroll(direction, .35f)
            device.waitForIdle(300)
        }
        capture("missing-fact"); error("Exact visible fact unavailable: $label")
    }
    private fun capture(name: String) {
        if (!::evidence.isInitialized) return
        device.dumpWindowHierarchy(File(evidence, "$name.xml")); check(device.takeScreenshot(File(evidence, "$name.png")))
    }
    private fun invariant() {
        val current = fileHashes("jobs"); assertEquals(priorJobs.keys, current.keys)
        for ((name, sha) in priorJobs) if (name != "$jobID.json") assertEquals("Unrelated job changed", sha, current[name])
        val j = job()
        val mutable = setOf("updatedAt", "revision", "exportState", "exportAttemptId", "exportDestination", "exportKind", "exportError", "exportBytes", "exportVerified", "exportTarget", "exportSystemConfirmed", "exportCleanupPending")
        assertEquals(keys(originalJob), keys(j))
        for (key in keys(originalJob) - mutable) assertEquals("Immutable job field $key", originalJob.get(key).toString(), j.get(key).toString())
        assertEquals(priorInputs, inputs()); assertEquals(resultSHA, hash(owned(j.getString("resultPath"))))
        assertEquals(binding.getLong("resultBytes"), owned(j.getString("resultPath")).length())
        val journals = fileHashes("export-journal")
        for ((name, sha) in priorJournals) assertEquals("Old export journal changed", sha, journals[name])
        assertTrue((journals.keys - priorJournals.keys).size <= 2)
    }
    private fun checkpoint(stage: String) {
        check(stage in stages); invariant(); capture(stage)
        val marker = JSONObject().put("caseRun", run).put("productSource", source).put("apkSHA256", binding.getString("apkSHA256"))
            .put("stage", stage).put("elapsedMs", SystemClock.elapsedRealtime() - started).put("jobID", jobID).put("resultSHA256", resultSHA)
            .put("firstAttempt", firstAttempt).put("secondAttempt", secondAttempt).put("folderLabel", folder).put("treeURI", tree)
            .put("firstName", name(1)).put("secondName", name(2)).put("canceledName", name(3))
        val bytes = marker.toString().toByteArray(); val path = File(evidence, "$stage-observed.json"); val pending = File(evidence, "$stage-observed.pending")
        check(!path.exists() && pending.createNewFile()); pending.writeBytes(bytes); check(pending.renameTo(path))
        val ack = File(evidence, "$stage-host-ack.json"); check(!ack.exists())
        Log.i("Phase2RememberedExport", "PHASE2_CURRENT_REMEMBERED_EXPORT_V2_OBSERVED $marker")
        await("Fresh exact host audit ACK: $stage", 90000) {
            invariant()
            if (!ack.exists()) false else {
                val a = json(ack)
                assertEquals(setOf("caseRun", "productSource", "apkSHA256", "stage", "markerSHA256", "hostAuditPassed", "priorPrivatePreserved", "priorDonorPreserved", "noNewInputJobEncode", "typedExportChangesOnly", "externalCopiesVerified", "strictMetadataPreserved"), keys(a))
                for (k in listOf("caseRun", "productSource", "apkSHA256", "stage")) assertEquals(marker.get(k), a.get(k))
                assertEquals(hash(bytes), a.getString("markerSHA256"))
                for (k in keys(a) - setOf("caseRun", "productSource", "apkSHA256", "stage", "markerSHA256")) assertTrue(a.get(k) is Boolean && a.getBoolean(k))
                true
            }
        }
    }
    @Before fun prepare() {
        check(runtimeReleased && expectedAppAPK.matches(Regex("[a-f0-9]{64}")) && expectedUICompileIntent.matches(Regex("[a-f0-9]{64}"))) { "Default-disabled TEST-only observer" }
        val args = InstrumentationRegistry.getArguments()
        assertEquals(expectedUICompileIntent, args.getString("phase2CurrentRememberedV2CompileIntent"))
        assertEquals("current1a3-remembered-local-folder-two-explicit-saves-and-filename-cancel-v2", args.getString("phase2CurrentRememberedV2Permit"))
        assertEquals("emulator-5592", args.getString("phase2CurrentRememberedV2Serial"))
        assertEquals("video_converter_phase0_16kb", device.executeShellCommand("getprop ro.boot.qemu.avd_name").trim())
        assertEquals("16384", device.executeShellCommand("getconf PAGE_SIZE").trim())
        assertEquals("1", device.executeShellCommand("getprop ro.kernel.qemu").trim())
        assertEquals("com.example.video_converter", context.packageName)
        check(context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0)
        run = checkNotNull(args.getString("phase2CurrentRememberedV2CaseRun")); require(run.matches(Regex("[a-f0-9]{32}")))
        val raw = checkNotNull(args.getString("phase2CurrentRememberedV2Binding")); require(raw.toByteArray().size <= 16384); binding = JSONObject(raw)
        assertEquals(setOf("caseRun", "productSource", "apkSHA256", "compileBindingSHA256", "receiverManifestSHA256", "receiverFileCount", "donorManifestSHA256", "donorFileCount", "jobID", "jobRecordSHA256", "resultSHA256", "resultBytes", "libraryOpenLabel", "pickerPackage", "localRootLabel", "preflightPassed"), keys(binding))
        assertEquals(run, binding.getString("caseRun")); assertEquals(source, binding.getString("productSource")); assertEquals(true, binding.get("preflightPassed"))
        for (k in listOf("apkSHA256", "compileBindingSHA256", "receiverManifestSHA256", "donorManifestSHA256", "jobRecordSHA256", "resultSHA256")) require(binding.getString(k).matches(Regex("[a-f0-9]{64}")))
        assertEquals(expectedAppAPK, binding.getString("apkSHA256")); assertEquals(expectedAppAPK, hash(File(context.applicationInfo.sourceDir)))
        assertTrue(binding.getInt("receiverFileCount") >= 1907); assertTrue(binding.getInt("donorFileCount") > 0); assertEquals(111399L, job().getLong("sourceBytes"))
        assertEquals("a306fc5eae66d96bf2cad6ea85e1be713e154b09c6acb9c2e255da9eb8dc58af", job().getString("sourceSha256"))
        assertTrue(jobID.matches(Regex("[0-9]{10,20}-[a-f0-9]{8,32}"))); assertEquals(binding.getString("jobRecordSHA256"), hash(owned("jobs/$jobID.json")))
        assertTrue(binding.getString("pickerPackage") in setOf("com.google.android.documentsui", "com.android.documentsui"))
        assertTrue(binding.getString("localRootLabel").isNotBlank()); assertFalse(binding.getString("localRootLabel").equals("Downloads", true))
        assertTrue(binding.getString("libraryOpenLabel").isNotBlank())
        // Reading private cached preference is permitted. Do not query grants/providers on startup.
        assertTrue("First-folder case needs no previous remembered preference", preference.all.isEmpty())
        assertEquals("1792563107502219-8a9224aa4a9664bc", jobID)
        assertEquals(341579L, binding.getLong("resultBytes")); assertEquals("5771d7ebd9c62d2342c0dae7beddeab33a32c51b7f615d6a36f524ed61691b0b", resultSHA)
        originalJob = job(); assertEquals("completed", originalJob.getString("state")); assertFalse(originalJob.getBoolean("exportCleanupPending"))
        assertTrue(originalJob.getString("exportState") in setOf("none", "saved", "canceled", "failed"))
        assertTrue(owned("jobs").listFiles().orEmpty().filter { it.extension == "json" }.none { json(it).getString("state") in setOf("ready", "inspecting", "processing", "validating") })
        priorJobs = fileHashes("jobs"); priorJournals = fileHashes("export-journal"); priorInputs = inputs()
        val parent = File(checkNotNull(context.getExternalFilesDir(null)).canonicalFile, "phase2-current-remembered-export-v2")
        check(!Files.isSymbolicLink(parent.toPath())); val fresh = File(parent, run); check(!fresh.exists()); check(fresh.mkdirs()); evidence = fresh
        started = SystemClock.elapsedRealtime()
        context.startActivity(context.packageManager.getLaunchIntentForPackage(context.packageName)!!.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK))
        await("Launched application foreground") { device.currentPackageName == context.packageName }
        await("Loaded Library") { foreground(); !device.hasObject(By.pkg(context.packageName).descStartsWith("Loading saved jobs")) && !device.hasObject(By.pkg(context.packageName).textStartsWith("Loading saved jobs")) && labels(context.packageName, "Add media").size == 1 }
        ownTap(binding.getString("libraryOpenLabel"))
        await("Existing verified Result") { foreground(); visible("Your result") }
        invariant()
    }
    private fun filenameField(): UiObject2 {
        foreground()
        val fields = device.findObjects(By.pkg(context.packageName).clazz("android.widget.EditText").enabled(true))
        assertEquals("One fully visible owned filename field", 1, fields.size)
        val field = fields.single()
        val b = field.visibleBounds
        check(field.isClickable && b.width() > 0 && b.height() > 0 && b.left >= 0 && b.top >= 0 && b.right <= device.displayWidth && b.bottom <= device.displayHeight)
        return field
    }
    private fun emptyReviewedFilename(): Boolean {
        val field = filenameField()
        return field.isFocused && field.text.isNullOrEmpty() &&
            visible("200 characters remaining") && visible("Will save as: Converted.mp4")
    }
    private fun typeReviewedName(index: Int) {
        require(index in 1..3)
        val value = name(index)
        require(value.matches(Regex("Phase2-Remembered-[a-f0-9]{32}-[1-3]\\.mp4")))
        var frame: Rect? = null
        var since = 0L
        await("Unique stable owned filename field") {
            val next = filenameField().visibleBounds
            if (frame != next) { frame = Rect(next); since = SystemClock.elapsedRealtime() }
            SystemClock.elapsedRealtime() - since >= 400
        }
        val field = filenameField()
        check(field.visibleBounds == frame)
        field.click() // One focus tap; no mutating tap retry.
        await("Owned filename field focused") { filenameField().isFocused }
        val initial = filenameField()
        check(initial.isFocused && initial.text == "Converted")
        val clearDeadline = SystemClock.elapsedRealtime() + 30000
        assertTrue(device.pressKeyCode(KeyEvent.KEYCODE_MOVE_END))
        for (remaining in 8 downTo 0) {
            val beforeDelete = filenameField()
            check(beforeDelete.isFocused && beforeDelete.text == "Converted".take(remaining + 1))
            check(SystemClock.elapsedRealtime() < clearDeadline)
            assertTrue(device.pressKeyCode(KeyEvent.KEYCODE_DEL)) // Exactly nine, never retry a key.
            val budget = clearDeadline - SystemClock.elapsedRealtime()
            check(budget > 0)
            await("Exact keyboard-cleared filename prefix: $remaining", budget) {
                if (remaining == 0) emptyReviewedFilename() else {
                    val f = filenameField()
                    f.isFocused && f.text == "Converted".take(remaining)
                }
            }
        }
        check(SystemClock.elapsedRealtime() < clearDeadline && emptyReviewedFilename())
        instrumentation.sendStringSync(value) // Genuine bounded ASCII key events, not accessibility setText.
        await("Exact reviewed filename") { val f = filenameField(); f.isFocused && f.text == value && visible("Will save as: $value") }
    }
    private fun reviewName(index: Int, reuse: Boolean) {
        ownTap("Save to Files")
        await("Filename dialog ready") { foreground(); visible(if (reuse) "Last saved folder: $folder. If access has changed, choose a folder again." else "Choose a folder when you save. A verified save remembers that folder.") }
        typeReviewedName(index)
        if (reuse) {
            val controls = labels(context.packageName, "Choose a different folder"); assertEquals(1, controls.size)
            assertTrue("Visible reuse checkbox semantics required", controls.single().isCheckable)
            assertFalse("Reuse must remain selected", controls.single().isChecked)
        }
    }
    private fun createFreshLocalFolder() {
        val picker = binding.getString("pickerPackage")
        await("Actual document-tree picker") { device.currentPackageName == picker }
        capture("actual-tree-picker")
        fun currentLocalRootTitle(): Boolean {
            foreground(picker)
            val toolbars = device.findObjects(By.res("$picker:id/toolbar")); check(toolbars.size <= 1)
            val toolbar = toolbars.singleOrNull() ?: return false
            val exact = (toolbar.findObjects(By.text(binding.getString("localRootLabel"))) + toolbar.findObjects(By.desc(binding.getString("localRootLabel"))))
                .distinctBy { it.visibleBounds.toShortString() }
                .filter { it.isEnabled && it.visibleBounds.width() > 0 && it.visibleBounds.height() > 0 }
            check(exact.size <= 1)
            return exact.size == 1
        }
        await("Exact current local root or observed root navigation") {
            foreground(picker); currentLocalRootTitle() || actionNodes(picker, "Show roots").size == 1
        }
        if (observation { currentLocalRootTitle() } != true) {
            tap(picker, "Show roots") { check(!currentLocalRootTitle()) }
            await("Exact observed local root choice") { foreground(picker); actionNodes(picker, binding.getString("localRootLabel")).size == 1 }
            tap(picker, binding.getString("localRootLabel"))
        }
        await("Exact current local root without colliding child") {
            foreground(picker); currentLocalRootTitle() && !device.hasObject(By.pkg(picker).text(folder))
        }
        // C15 showed this exact enabled native toolbar control at the local root.
        // Match its resource and stable action bounds before one final tap.
        tap(picker, "New folder") {
            check(currentLocalRootTitle())
            val toolbars = device.findObjects(By.res("$picker:id/toolbar")); assertEquals(1, toolbars.size)
            val buttons = toolbars.single().findObjects(By.res("$picker:id/option_menu_create_dir"))
                .filter { it.isEnabled && it.isClickable && it.visibleBounds.width() > 0 && it.visibleBounds.height() > 0 }
            assertEquals(1, buttons.size)
            val actions = actionNodes(picker, "New folder"); assertEquals(1, actions.size)
            check(actions.single().visibleBounds == buttons.single().visibleBounds)
        }
        fun nativeFolderField(): UiObject2 {
            foreground(picker)
            val fields = device.findObjects(By.pkg(picker).clazz("android.widget.EditText").enabled(true)); assertEquals(1, fields.size)
            val field = fields.single(); val bounds = field.visibleBounds
            check(field.isClickable && bounds.width() > 0 && bounds.height() > 0 && bounds.left >= 0 && bounds.top >= 0 && bounds.right <= device.displayWidth && bounds.bottom <= device.displayHeight)
            return field
        }
        await("Actual bounded native new-folder field") {
            foreground(picker); device.findObjects(By.pkg(picker).clazz("android.widget.EditText").enabled(true)).size == 1 && nativeFolderField().visibleBounds.width() > 0
        }
        nativeFolderField().text = folder // One native editable ACTION_SET_TEXT, never retry.
        await("Exact native new-folder name readback") { nativeFolderField().text == folder }
        tap(picker, "OK") { check(nativeFolderField().text == folder) }
        fun currentChildTitle(): Boolean {
            val toolbars = device.findObjects(By.res("$picker:id/toolbar")); check(toolbars.size <= 1)
            val toolbar = toolbars.singleOrNull() ?: return false
            val exact = (toolbar.findObjects(By.text(folder)) + toolbar.findObjects(By.desc(folder)))
                .distinctBy { it.visibleBounds.toShortString() }
                .filter { it.isEnabled && it.visibleBounds.width() > 0 && it.visibleBounds.height() > 0 }
            check(exact.size <= 1)
            return exact.size == 1
        }
        // A child ROW named folder does not establish the current directory.
        // If creation did not auto-enter, fail before selecting/granting a parent.
        await("Exact fresh child is current native toolbar directory") {
            foreground(picker); currentChildTitle() && labels(picker, "USE THIS FOLDER").size == 1
        }
        capture("fresh-child-before-use")
        tap(picker, "USE THIS FOLDER") { check(currentChildTitle()) { "Fresh child directory changed before grant" } }
        // Native system confirmation belongs to this exact returned tree selection.
        await("Actual directory grant confirmation") { device.currentPackageName == picker && labels(picker, "ALLOW").size == 1 }
        tap(picker, "ALLOW")
    }
    private fun verified(index: Int): String {
        await("Native copy and readback verified", 60000) { foreground(); job().optString("exportState") == "saved" && job().optBoolean("exportVerified") }
        see("Saved copy verified.")
        val j = job(); val id = j.getString("exportAttemptId"); assertTrue(id.matches(Regex("[A-Za-z0-9-]{8,120}")))
        assertEquals("save", j.getString("exportKind")); assertEquals("files", j.getString("exportTarget")); assertFalse(j.getBoolean("exportCleanupPending"))
        assertEquals(binding.getLong("resultBytes"), j.getLong("exportBytes"))
        val journal = json(owned("export-journal/$id.json"))
        assertEquals(setOf("schemaVersion", "attempt", "source", "target", "name", "bytes", "sha256", "phase", "destination", "cleanupPending"), keys(journal))
        assertEquals(1, journal.getInt("schemaVersion")); assertEquals(id, journal.getString("attempt")); assertEquals("verified", journal.getString("phase"))
        assertEquals("files", journal.getString("target")); assertEquals(name(index), journal.getString("name")); assertEquals(resultSHA, journal.getString("sha256"))
        assertEquals(originalJob.getString("resultPath"), journal.getString("source")); assertEquals(j.getString("exportDestination"), journal.getString("destination"))
        assertEquals(binding.getLong("resultBytes"), journal.getLong("bytes")); assertFalse(journal.getBoolean("cleanupPending"))
        assertEquals(folder, preference.getString("label", null)); assertEquals(setOf("tree", "label"), preference.all.keys)
        val currentTree = checkNotNull(preference.getString("tree", null)); if (index == 1) tree = currentTree else assertEquals(tree, currentTree)
        val uri = Uri.parse(tree); assertTrue(DocumentsContract.isTreeUri(uri)); assertTrue(RememberedFolderAccess.permits(uri, context.contentResolver.persistedUriPermissions.map { RememberedFolderAccess.Grant(it.uri, it.isReadPermission, it.isWritePermission) }))
        assertEquals("primary:$folder", DocumentsContract.getTreeDocumentId(uri))
        val destination = Uri.parse(journal.getString("destination")); assertEquals(uri.authority, destination.authority)
        assertEquals("primary:$folder/${name(index)}", DocumentsContract.getDocumentId(destination))
        assertEquals(index, (fileHashes("export-journal").keys - priorJournals.keys).size)
        invariant(); return id
    }
    @Test fun realLocalChildFolderFirstSaveRememberedReuseAndFilenameCancel() {
        reviewName(1, false); checkpoint("firstNameReviewed"); ownTap("Save file")
        createFreshLocalFolder(); firstAttempt = verified(1); checkpoint("firstVerified")
        reviewName(2, true); checkpoint("reuseNameReviewed"); ownTap("Save file")
        // Foreground must remain app throughout reuse; a picker is a failure, never dismissed/retried.
        val deadline = SystemClock.elapsedRealtime() + 60000
        while (SystemClock.elapsedRealtime() < deadline) {
            foreground(); if (job().optString("exportState") == "saved" && job().optString("exportAttemptId") != firstAttempt) break
            SystemClock.sleep(50)
        }
        secondAttempt = verified(2); assertNotEquals(firstAttempt, secondAttempt); checkpoint("secondVerified")
        val jobBeforeCancel = hash(owned("jobs/$jobID.json")); val journalsBeforeCancel = fileHashes("export-journal"); val prefBeforeCancel = preference.all.toMap()
        reviewName(3, true); ownTap("Cancel")
        await("Filename cancel returns without external action") { foreground(); !visible("Will save as: ${name(3)}") && visible("Your result") }
        assertEquals(jobBeforeCancel, hash(owned("jobs/$jobID.json"))); assertEquals(journalsBeforeCancel, fileHashes("export-journal")); assertEquals(prefBeforeCancel, preference.all)
        checkpoint("filenameCanceled")
    }
    @After fun retain() {
        if (!::evidence.isInitialized) return
        capture("final"); invariant()
        // Host always retains copies/folder/grants and restores all four original APKs.
    }
}
