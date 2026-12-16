package com.example.video_converter

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ContentValues
import android.content.ClipData
import android.content.Intent
import android.net.Uri
import android.os.CancellationSignal
import android.os.ParcelFileDescriptor
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.os.Environment
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.Closeable
import java.io.File
import java.io.IOException
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors

/** System destinations stay opaque; never turn a provider URI into a file path. */
class MediaPlatform(private val activity: Activity, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler, EventChannel.StreamHandler {
    companion object { private const val CREATE = 62001 }
    private class Attempt(val id: String, val readOnly: Boolean = false, val library: Boolean = false) {
        var uri: Uri? = null
        var rememberedFolder: Uri? = null
        var folderLabel: String? = null
        var canceled = false
        var committed = false
        var deleted = false
        var io: Closeable? = null
        val signal = CancellationSignal()
    }
    private val attempts = ConcurrentHashMap<String, Attempt>()
    private val worker = Executors.newSingleThreadExecutor()
    private val journal = ExportJournal(File(activity.filesDir, "export-journal"))
    private var events: EventChannel.EventSink? = null
    private var picker: MethodChannel.Result? = null
    private var pickerAttempt: Attempt? = null
    @Volatile private var testPhase: String? = null
    @Volatile private var reachedTestPhase: String? = null
    private val debuggable get() = activity.applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE != 0
    private fun testGate(phase: String, id: String) {
        if (!debuggable || testPhase != phase) return
        reachedTestPhase = phase
        // A separate-entry-point harness deliberately holds this native worker
        // so the host can kill the real process at an observed boundary.
        val marker = File(activity.filesDir, "phase0-export-harness/gate.json")
        marker.parentFile!!.mkdirs()
        marker.outputStream().use { it.write(org.json.JSONObject().put("phase", phase).put("attempt", id).toString().toByteArray()); it.fd.sync() }
        java.util.concurrent.CountDownLatch(1).await(45, java.util.concurrent.TimeUnit.SECONDS)
        throw InterruptedException("Test gate expired")
    }
    val pendingPickerId: String? get() = pickerAttempt?.id
    fun restorePicker(id: String?) {
        if (id == null || pickerAttempt != null) return
        try {
            if (journal.read(id)?.getString("phase") == "prepared") {
                val state = Attempt(id)
                attempts[id] = state; pickerAttempt = state
            }
        } catch (_: Exception) { /* Retain uncertain metadata, never guess a URI. */ }
    }
    init {
        MethodChannel(messenger, "video_converter/media_platform").setMethodCallHandler(this)
        EventChannel(messenger, "video_converter/media_platform_events").setStreamHandler(this)
    }
    override fun onListen(arguments: Any?, sink: EventChannel.EventSink) { events = sink }
    override fun onCancel(arguments: Any?) { events = null }
    private fun source(call: MethodCall): File {
        val path = call.argument<String>("path") ?: throw IllegalArgumentException()
        val file = File(path).canonicalFile
        val relative = file.relativeTo(activity.filesDir.canonicalFile).invariantSeparatorsPath
        val media = relative.startsWith("results/") && file.parentFile?.name?.startsWith("result-") == true &&
            file.name in listOf("result.mp4", "result.mp3", "result.m4a", "result.wav")
        val report = relative.matches(Regex("diagnostics/report-[a-z0-9-]{8,100}/diagnostics\\.json")) &&
            file.length() in 1L..65536L
        require(file.isFile && (media || report))
        return file
    }
    private fun attemptId(call: MethodCall): String {
        val id = call.argument<String>("attempt") ?: throw IllegalArgumentException()
        require(id.matches(Regex("[a-zA-Z0-9-]{8,120}")))
        return id
    }
    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "configureStorageIoTest" -> {
                    if (!debuggable) { result.notImplemented(); return }
                    StorageIoGate.configure(activity, call.argument<String>("kind")!!, attemptId(call))
                    result.success(null)
                }
                "storageCapacity" -> {
                    val path = call.argument<String>("path")
                    worker.execute {
                        try {
                            val directory = File(path ?: throw IllegalArgumentException()).canonicalFile
                            require(directory.isDirectory && listOf(activity.filesDir, activity.cacheDir).any {
                                directory == it.canonicalFile || directory.path.startsWith(it.canonicalPath + File.separator) })
                            val capacity = StorageCapacity.available(directory)
                            activity.runOnUiThread { result.success(capacity) }
                        } catch (_: Exception) { activity.runOnUiThread { result.error("storageUnavailable", null, null) } }
                    }
                }
                "openProjectLink" -> {
                    val url = call.argument<String>("url")
                    if (url != "https://clipsail.app" && url != "https://github.com/roman10/clipsail") {
                        result.success(false)
                        return
                    }
                    try {
                        activity.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)))
                        result.success(true)
                    } catch (_: ActivityNotFoundException) {
                        result.success(false)
                    }
                }
                "diagnosticEnvironment" -> result.success(mapOf(
                    "osVersion" to android.os.Build.VERSION.RELEASE,
                    "apiLevel" to android.os.Build.VERSION.SDK_INT,
                    "appVersion" to activity.packageManager.getPackageInfo(activity.packageName, 0).versionName,
                    "appBuild" to activity.packageManager.getPackageInfo(activity.packageName, 0).longVersionCode.toString()))
                "configureExportTest" -> {
                    if (!debuggable) { result.notImplemented(); return }
                    val phase = call.argument<String>("phase")!!
                    require(phase in listOf("selected", "writing", "copied", "verified"))
                    testPhase = phase; reachedTestPhase = null; result.success(null)
                }
                "exportTestStatus" -> {
                    if (!debuggable) { result.notImplemented(); return }
                    result.success(reachedTestPhase)
                }
                "rememberedFolderLabel" -> {
                    // Cached private text only: no URI resolution, grant query or provider I/O.
                    result.success(folderPreference().getString("label", null)?.takeIf { safeFolderLabel(it) == it })
                }
                "chooseSave" -> {
                    val file = source(call)
                    if (pickerAttempt != null) { result.error("busy", null, null); return }
                    val id = attemptId(call)
                    val target = call.argument<String>("target") ?: "files"
                    require(target == "files" || target == "library")
                    val state = Attempt(id, library = target == "library")
                    val name = call.argument<String>("name")!!
                    require(name.matches(Regex("[a-zA-Z0-9.-]{1,160}")) && !name.startsWith("."))
                    if (state.library) {
                        require(file.extension == "mp4" && name.endsWith(".mp4") && call.argument<String>("mime") == "video/mp4")
                        attempts[id] = state
                        worker.execute { chooseLibrary(call, file, name, state, result) }
                        return
                    }
                    val rememberFolder = call.argument<Boolean>("rememberFolder") == true
                    attempts[id] = state
                    picker = result; pickerAttempt = state
                    worker.execute {
                      try {
                        journal.prepare(id, sourceKey(file), name, call.argument<Number>("bytes")!!.toLong(),
                            call.argument<String>("sha256")!!)
                        if (rememberFolder && call.argument<Boolean>("useRememberedFolder") == true) {
                            val remembered = rememberedTree(state)
                            if (remembered != null) {
                                selectFolder(remembered, call.argument<String>("mime")!!, name, state, result)
                                return@execute
                            }
                        }
                        val intent = Intent(activity, ExportPickerActivity::class.java)
                            .putExtra("attempt", id).putExtra("name", name)
                            .putExtra("mime", call.argument<String>("mime")).putExtra("folder", rememberFolder)
                        activity.runOnUiThread {
                            try {
                                if (canceled(state)) { picker = null; pickerAttempt = null; attempts.remove(id); result.success(null) }
                                else activity.startActivityForResult(intent, CREATE)
                            } catch (_: Exception) {
                                picker = null; pickerAttempt = null; attempts.remove(id)
                                result.error("destinationUnavailable", null, null)
                            }
                        }
                      } catch (_: Exception) {
                        activity.runOnUiThread {
                            picker = null; pickerAttempt = null; attempts.remove(id)
                            result.error("outcomeUnknown", null, null)
                        }
                      }
                    }
                }
                "writeCopy" -> {
                    val id = attemptId(call)
                    val state = attempts[id] ?: throw IllegalArgumentException()
                    require(state.uri?.toString() == call.argument<String>("destination"))
                    val bytes = call.argument<Number>("bytes")!!.toLong()
                    val hash = call.argument<String>("sha256")!!
                    worker.execute { write(call, state, bytes, hash, result) }
                }
                "cancelExport" -> {
                    val state = attempts[attemptId(call)]
                    if (state != null) {
                        synchronized(state) {
                            if (!state.committed) {
                                state.canceled = true
                                state.signal.cancel()
                                try { state.io?.close() } catch (_: Exception) {}
                            }
                        }
                        worker.execute { if (canceled(state) && !state.readOnly) removeCreated(state) }
                        if (pickerAttempt === state) activity.finishActivity(CREATE)
                    }
                    result.success(null)
                }
                "checkSave" -> {
                    val id = attemptId(call)
                    if (attempts.containsKey(id)) { result.error("busy", null, null); return }
                    val state = Attempt(id, readOnly = true)
                    attempts[id] = state
                    worker.execute { checkSave(call, state, result) }
                }
                "share", "open" -> {
                    val file = source(call)
                    val mime = call.argument<String>("mime")!!
                    require(call.method != "open" || file.extension != "json")
                    val label = if (file.extension == "json") "Diagnostic report" else "Converted media"
                    val own = FileProvider.getUriForFile(activity, "${activity.packageName}.results", file)
                    val target = call.argument<String>("destination")?.let {
                        Uri.parse(it).also { uri -> require(uri.scheme == "content") }
                    } ?: own
                    val intent = if (call.method == "share") Intent(Intent.ACTION_SEND).apply {
                        type = mime; putExtra(Intent.EXTRA_STREAM, own)
                        clipData = ClipData.newRawUri(label, own)
                    } else Intent(Intent.ACTION_VIEW).apply {
                        setDataAndType(target, mime)
                        clipData = ClipData.newRawUri(label, target)
                    }
                    intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    try {
                        activity.startActivity(if (call.method == "share") Intent.createChooser(intent, "Share ${label.lowercase()}") else intent)
                        // Android exposes chooser launch, not recipient delivery.
                        result.success(if (call.method == "share") "handedOff" else null)
                    } catch (_: ActivityNotFoundException) {
                        result.error("unavailableViewer", null, null)
                    }
                }
                else -> result.notImplemented()
            }
        } catch (_: SecurityException) {
            result.error("permissionDenied", null, null)
        } catch (error: Exception) {
            result.error(if (StorageCapacity.isFull(error)) "insufficientStorage" else "invalidResult", null, null)
        }
    }
    fun onActivityResult(code: Int, outcome: Int, data: Intent?): Boolean {
        if (code != CREATE) return false
        val callback = picker
        val state = pickerAttempt ?: return true
        // Ignore callbacks from an earlier proxy before touching this attempt.
        if (data?.getStringExtra("attempt") != state.id) return true
        picker = null; pickerAttempt = null
        val uri = data?.data
        if (outcome != Activity.RESULT_OK || uri == null || uri.scheme != "content") {
            attempts.remove(state.id)
            worker.execute { try { journal.update(state.id, "canceled") } catch (_: Exception) {} }
            callback?.success(null); return true
        }
        try {
            val grantFlags = data?.flags ?: 0
            val flags = (grantFlags and (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION))
            if (grantFlags and Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION != 0) {
                activity.contentResolver.takePersistableUriPermission(uri, flags)
            }
        } catch (_: SecurityException) { /* Temporary access may still permit this explicit save. */ }
        if (data?.getBooleanExtra("folder", false) == true) {
            // A lost Dart continuation never authorizes creating a document later.
            if (callback == null) { attempts.remove(state.id); return true }
            worker.execute {
                try {
                    val entry = journal.read(state.id) ?: throw IllegalArgumentException()
                    selectFolder(uri, mimeForName(entry.getString("name")), entry.getString("name"), state, callback)
                } catch (_: Exception) {
                    attempts.remove(state.id)
                    activity.runOnUiThread { callback.error("outcomeUnknown", null, null) }
                }
            }
            return true
        }
        state.uri = uri
        worker.execute {
            try {
                // Persist the provider reference before crossing the Dart boundary.
                journal.update(state.id, "selected", uri.toString())
                testGate("selected", state.id)
                if (canceled(state)) {
                    val cleanupPending = !removeCreated(state)
                    journal.update(state.id, "canceled", cleanupPending = cleanupPending)
                    attempts.remove(state.id)
                    activity.runOnUiThread {
                        if (cleanupPending) callback?.error("failed", null, mapOf("cleanupPending" to true))
                        else callback?.success(null)
                    }
                } else {
                    // A recreated Activity can receive a result after Dart's
                    // continuation is gone. Retain it for explicit checking.
                    if (callback == null) attempts.remove(state.id)
                    activity.runOnUiThread { callback?.success(uri.toString()) }
                }
            } catch (_: Exception) {
                attempts.remove(state.id)
                activity.runOnUiThread { callback?.error("outcomeUnknown", null, mapOf("cleanupPending" to true)) }
            }
        }
        return true
    }
    private fun folderPreference() = activity.getSharedPreferences("verified-export-folder-v1", android.content.Context.MODE_PRIVATE)
    private fun safeFolderLabel(raw: String) = raw.filter { !it.isISOControl() }.take(128).ifBlank { "Saved folder" }
    private fun mimeForName(name: String) = when (name.substringAfterLast('.')) {
        "mp4" -> "video/mp4"; "mp3" -> "audio/mpeg"; "m4a" -> "audio/mp4"; "wav" -> "audio/wav"; "json" -> "application/json"
        else -> throw IllegalArgumentException()
    }
    private fun treeDocument(tree: Uri): Uri {
        require(tree.scheme == "content" && tree.toString().length <= 131072 && DocumentsContract.isTreeUri(tree))
        return DocumentsContract.buildDocumentUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))
    }
    /** Only called on the worker after explicit chooseSave and its Prepared journal. */
    private fun folderLabel(tree: Uri, state: Attempt): String {
        val columns = arrayOf(DocumentsContract.Document.COLUMN_MIME_TYPE, DocumentsContract.Document.COLUMN_FLAGS,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME)
        activity.contentResolver.query(treeDocument(tree), columns, null, null, null, state.signal).use { cursor ->
            require(cursor != null && cursor.moveToFirst())
            require(cursor.getString(0) == DocumentsContract.Document.MIME_TYPE_DIR)
            require(cursor.getInt(1) and DocumentsContract.Document.FLAG_DIR_SUPPORTS_CREATE != 0)
            return safeFolderLabel(cursor.getString(2) ?: "Saved folder")
        }
    }
    private fun persistedTree(tree: Uri) = RememberedFolderAccess.permits(tree,
        activity.contentResolver.persistedUriPermissions.map {
            RememberedFolderAccess.Grant(it.uri, it.isReadPermission, it.isWritePermission)
        })
    private fun rememberedTree(state: Attempt): Uri? = try {
        val raw = folderPreference().getString("tree", null)
        if (raw == null) null else Uri.parse(raw).takeIf { tree ->
            persistedTree(tree) && folderLabel(tree, state).isNotEmpty()
        }
    } catch (_: Exception) { null } // No external creation happened; the real picker is the fallback.
    private fun selectFolder(tree: Uri, mime: String, name: String, state: Attempt, callback: MethodChannel.Result) {
        try {
            if (canceled(state)) throw InterruptedException()
            val label = folderLabel(tree, state)
            val persisted = persistedTree(tree)
            if (canceled(state)) throw InterruptedException()
            // Once creation is attempted, an error is uncertain: never retry/fallback automatically.
            journal.update(state.id, "creating")
            val created = DocumentsContract.createDocument(activity.contentResolver, treeDocument(tree), mime, name)
                ?: throw IOException()
            require(created.scheme == "content")
            state.uri = created
            if (persisted) { state.rememberedFolder = tree; state.folderLabel = label }
            journal.update(state.id, "selected", created.toString())
            testGate("selected", state.id)
            if (canceled(state)) {
                val pending = !removeCreated(state)
                journal.update(state.id, "canceled", cleanupPending = pending)
                attempts.remove(state.id)
                activity.runOnUiThread {
                    if (pending) callback.error("failed", null, mapOf("cleanupPending" to true))
                    else callback.success(null)
                }
            } else activity.runOnUiThread { callback.success(created.toString()) }
        } catch (error: Exception) {
            attempts.remove(state.id)
            if (error is InterruptedException && state.uri == null) {
                try { journal.update(state.id, "canceled") } catch (_: Exception) {}
                activity.runOnUiThread { callback.success(null) }
            } else activity.runOnUiThread { callback.error("outcomeUnknown", null, null) }
        } finally {
            activity.runOnUiThread { if (pickerAttempt === state) { picker = null; pickerAttempt = null } }
        }
    }
    private fun chooseLibrary(call: MethodCall, file: File, name: String, state: Attempt, callback: MethodChannel.Result) {
        try {
            journal.prepare(state.id, sourceKey(file), name, call.argument<Number>("bytes")!!.toLong(),
                call.argument<String>("sha256")!!, target = "library")
            if (canceled(state)) throw InterruptedException()
            val values = ContentValues().apply {
                put(MediaStore.Video.Media.DISPLAY_NAME, name)
                put(MediaStore.Video.Media.MIME_TYPE, "video/mp4")
                put(MediaStore.Video.Media.RELATIVE_PATH, Environment.DIRECTORY_MOVIES + "/ClipSail")
                put(MediaStore.Video.Media.IS_PENDING, 1)
            }
            val uri = activity.contentResolver.insert(
                MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY), values) ?: throw IOException()
            state.uri = uri
            journal.update(state.id, "selected", uri.toString())
            if (canceled(state)) throw InterruptedException()
            testGate("selected", state.id)
            activity.runOnUiThread { callback.success(uri.toString()) }
        } catch (error: Exception) {
            val cleanup = !removeCreated(state)
            val canceled = canceled(state) || error is InterruptedException
            try { journal.update(state.id, if (canceled) "canceled" else "interrupted", cleanupPending = cleanup) } catch (_: Exception) {}
            attempts.remove(state.id)
            activity.runOnUiThread {
                if (canceled && !cleanup) callback.success(null)
                else callback.error(if (cleanup) "outcomeUnknown" else StorageCapacity.fileError(error, "destinationUnavailable"), null,
                    mapOf("cleanupPending" to cleanup))
            }
        }
    }
    private fun sourceKey(file: File) = file.relativeTo(activity.filesDir.canonicalFile).path
    private fun canceled(state: Attempt): Boolean = synchronized(state) { state.canceled }
    private fun hash(file: java.io.InputStream, state: Attempt): Pair<Long, String> {
        val digest = MessageDigest.getInstance("SHA-256")
        var bytes = 0L
        val buffer = ByteArray(256 * 1024)
        file.use {
            synchronized(state) { state.io = it }
            while (true) {
                if (canceled(state)) throw InterruptedException()
                val count = it.read(buffer)
                if (count < 0) break
                digest.update(buffer, 0, count); bytes += count
            }
        }
        return Pair(bytes, digest.digest().joinToString("") { "%02x".format(it) })
    }
    private fun removeCreated(state: Attempt): Boolean {
        if (state.readOnly) return false
        synchronized(state) { if (state.committed || state.deleted) return true }
        return try {
            val removed = state.uri?.let {
                if (state.library) activity.contentResolver.delete(it, null, null) == 1
                else DocumentsContract.deleteDocument(activity.contentResolver, it)
            } ?: true
            if (removed) synchronized(state) { state.deleted = true }
            removed
        } catch (_: Exception) { false }
    }
    private fun write(call: MethodCall, state: Attempt, expectedBytes: Long, expectedHash: String,
        callback: MethodChannel.Result) {
        var cleanupPending = false
        try {
            if (canceled(state)) throw InterruptedException()
            val file = source(call)
            require(expectedBytes > 0 && expectedHash.matches(Regex("[a-f0-9]{64}")))
            val uri = state.uri!!
            val entry = journal.bound(state.id, sourceKey(file), expectedBytes, expectedHash) ?: throw IllegalArgumentException()
            require(entry.getString("destination") == uri.toString() && entry.getString("phase") == "selected")
            journal.update(state.id, "writing")
            val digest = MessageDigest.getInstance("SHA-256")
            var bytes = 0L; var lastEvent = 0L
            val outputFd = activity.contentResolver.openFileDescriptor(uri, "w", state.signal) ?: throw IOException()
            val out = ParcelFileDescriptor.AutoCloseOutputStream(outputFd)
            out.use { output ->
                synchronized(state) { state.io = output }
                file.inputStream().use { input ->
                    val buffer = ByteArray(256 * 1024)
                    while (true) {
                        if (canceled(state)) throw InterruptedException()
                        val count = input.read(buffer)
                        if (count < 0) break
                        StorageIoGate.beforeWrite(activity, "export", state.id, bytes) { outputFd.fileDescriptor.sync() }
                        output.write(buffer, 0, count); digest.update(buffer, 0, count); bytes += count
                        if (bytes == count.toLong()) testGate("writing", state.id)
                        val now = System.nanoTime()
                        if (now - lastEvent > 50_000_000 || bytes == expectedBytes) {
                            lastEvent = now
                            val copied = bytes
                            activity.runOnUiThread { events?.success(mapOf("type" to "exportProgress",
                                "attempt" to state.id, "bytes" to copied, "total" to expectedBytes)) }
                        }
                    }
                    output.flush()
                }
            }
            val copiedHash = digest.digest().joinToString("") { "%02x".format(it) }
            if (bytes != expectedBytes || copiedHash != expectedHash) throw VerifyFailure()
            val inputFd = activity.contentResolver.openFileDescriptor(uri, "r", state.signal) ?: throw VerifyFailure()
            val input = ParcelFileDescriptor.AutoCloseInputStream(inputFd)
            val actual = hash(input, state)
            if (actual.first != expectedBytes || actual.second != expectedHash) throw VerifyFailure()
            testGate("copied", state.id)
            synchronized(state) {
                if (state.canceled) throw InterruptedException()
                if (state.library) {
                    // Once publishing starts the external outcome may be visible,
                    // even if the provider throws. Never delete after this point.
                    journal.update(state.id, "publishing")
                    state.committed = true; state.io = null
                    val values = ContentValues().apply { put(MediaStore.Video.Media.IS_PENDING, 0) }
                    check(activity.contentResolver.update(uri, values, null, null) == 1)
                } else { state.committed = true; state.io = null }
            }
            // A verified copy survives even if recording its receipt now fails.
            journal.update(state.id, "verified")
            // Preference is optional metadata, never authority to replay a copy.
            state.rememberedFolder?.let { tree ->
                try { folderPreference().edit().putString("tree", tree.toString())
                    .putString("label", state.folderLabel ?: "Saved folder").commit() } catch (_: Exception) {}
            }
            testGate("verified", state.id)
            activity.runOnUiThread { callback.success(mapOf("outcome" to "saved", "bytes" to bytes, "sha256" to copiedHash)) }
        } catch (error: Exception) {
            StorageIoGate.failed(activity, "export", state.id, error)
            val committed = synchronized(state) { state.committed }
            cleanupPending = if (committed) false else !removeCreated(state)
            if (!committed) try { journal.update(state.id, "interrupted", cleanupPending = cleanupPending) } catch (_: Exception) {}
            val isCanceled = canceled(state) || error is InterruptedException
            val code = when {
                committed -> "outcomeUnknown"
                error is VerifyFailure -> "verificationFailed"
                error is IllegalArgumentException -> "invalidResult"
                else -> StorageCapacity.fileError(error, "destinationUnavailable")
            }
            activity.runOnUiThread {
                if (isCanceled && !committed) callback.success(mapOf("outcome" to "canceled", "cleanupPending" to cleanupPending))
                else callback.error(code, null, mapOf("cleanupPending" to cleanupPending))
            }
        } finally {
            attempts.remove(state.id)
        }
    }
    private class VerifyFailure : Exception()
    private fun checkSave(call: MethodCall, state: Attempt, callback: MethodChannel.Result) {
        try {
            val bytes = call.argument<Number>("bytes")!!.toLong()
            val sha = call.argument<String>("sha256")!!
            val entry = journal.bound(state.id, sourceKey(source(call)), bytes, sha)
            val token = entry?.optString("destination")?.takeIf { it.isNotEmpty() }
            if (token == null) {
                activity.runOnUiThread { callback.success(mapOf("status" to "unknown")) }; return
            }
            val uri = Uri.parse(token).also { require(it.scheme == "content") }
            if (entry?.optString("target") == "library") {
                val cursor = activity.contentResolver.query(uri, arrayOf(MediaStore.Video.Media.IS_PENDING), null, null, null)
                val status = cursor?.use {
                    if (!it.moveToFirst()) "missing" else if (it.getInt(0) != 0) "incomplete" else "published"
                } ?: "unknown"
                if (status != "published") {
                    activity.runOnUiThread { callback.success(mapOf("status" to status, "destination" to token)) }; return
                }
            }
            val fd = activity.contentResolver.openFileDescriptor(uri, "r", state.signal) ?: throw IOException()
            val actual = hash(ParcelFileDescriptor.AutoCloseInputStream(fd), state)
            val verified = actual.first == bytes && actual.second == sha
            activity.runOnUiThread { callback.success(mapOf("status" to if (verified) "verified" else "incomplete",
                "destination" to token, "bytes" to actual.first, "sha256" to actual.second)) }
        } catch (error: Exception) {
            activity.runOnUiThread {
                if (canceled(state)) callback.success(mapOf("status" to "canceled"))
                else callback.error(if (error is SecurityException) "permissionDenied" else "destinationUnavailable", null, null)
            }
        } finally { attempts.remove(state.id) }
    }
    fun close() {
        attempts.values.forEach { state -> synchronized(state) {
            if (!state.committed) {
                state.canceled = true
                state.signal.cancel()
                try { state.io?.close() } catch (_: Exception) {}
            }
        }; worker.execute { if (canceled(state) && !state.readOnly) removeCreated(state) } }
        worker.shutdown()
    }
}
