package com.example.video_converter

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import io.flutter.plugin.common.*
import org.json.JSONObject
import java.io.*
import java.nio.file.Files
import java.security.MessageDigest
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/** Reads selected provider descriptors; never resolves a URI to a guessed path. */
class InputPlatform(private val activity: Activity, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler, EventChannel.StreamHandler {
    companion object {
        private const val PICK = 62002
        private const val MAX_INPUT_BYTES = 500_000_000L
        private val owner = Any()
        private var active: Attempt? = null
        private val worker = Executors.newSingleThreadExecutor()
        private val canceler = Executors.newFixedThreadPool(2)
        private class Delivery(val id: String, val uris: List<Uri>) {
            var status = if (uris.size > 1) "choosing" else "waiting"
            var selected: Int? = if (uris.size == 1) 0 else null
            var attempt: String? = null
            var error: String? = null
            var names: List<String?> = emptyList()
            var nameLookup: InboundNameLookup? = null
        }
        private val inbox = mutableListOf<Delivery>()
        private var inboundOwner: InputPlatform? = null
        private class BatchState(val id: String, val kind: String, val limit: Int, val callback: MethodChannel.Result, val delivery: Delivery? = null) {
            var canceled = false
            var picking = true
            var finished = false
            var uris: List<Uri> = emptyList()
            val entries = mutableListOf<Map<String, Any?>>()
        }
        private var batchState: BatchState? = null

    }
    private class Attempt(val id: String, val kind: String, val callback: MethodChannel.Result) {
        val canceled = AtomicBoolean(false)
        val finished = AtomicBoolean(false)
        val signal = CancellationSignal()
        val commit = Any()
        var committed = false
        var inbound = false
        var batchId: String? = null
        var ownsPending = false
        @Volatile var copying = false
        @Volatile var io: Closeable? = null
        fun check() { if (canceled.get()) throw InputFault("canceled") }
    }
    private class InputFault(val category: String) : Exception()
    private val store = Store(activity.filesDir.canonicalFile)
    private var local: Attempt? = null
    private var closed = false
    private var events: EventChannel.EventSink? = null
    private var inboundEvents: EventChannel.EventSink? = null
    private val nameHandler = Handler(Looper.getMainLooper())
    @Volatile private var testPhase: String? = null
    @Volatile private var reachedTestPhase: String? = null
    private val debuggable get() = activity.applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE != 0
    private fun testGate(phase: String, id: String) {
        if (!debuggable || testPhase != phase) return
        val marker = File(activity.filesDir, "phase0-input-harness/gate.json")
        marker.parentFile!!.mkdirs()
        val value = JSONObject().put("phase", phase).put("attempt", id).put("pid", android.os.Process.myPid()).put("held", true)
        Store.write(marker, value)
        reachedTestPhase = phase
        try { java.util.concurrent.CountDownLatch(1).await(45, java.util.concurrent.TimeUnit.SECONDS) }
        finally { reachedTestPhase = null; Store.write(marker, value.put("held", false)) }
        throw InputFault("canceled")
    }
    init {
        inboundOwner = this
        MethodChannel(messenger, "video_converter/input_platform").setMethodCallHandler(this)
        EventChannel(messenger, "video_converter/input_events").setStreamHandler(this)
        EventChannel(messenger, "video_converter/inbound_events").setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, sink: EventChannel.EventSink) { inboundEvents = sink; changed(); drainInbound() }
            override fun onCancel(arguments: Any?) { inboundEvents = null }
        })
    }
    override fun onListen(arguments: Any?, sink: EventChannel.EventSink) { events = sink }
    override fun onCancel(arguments: Any?) { events = null }
    private fun event(state: Attempt, phase: String, bytes: Long = 0, total: Long? = null) {
        activity.runOnUiThread { if (!closed) events?.success(mapOf("attempt" to state.id, "phase" to phase,
            "bytes" to bytes, "total" to total, "batch" to state.batchId)) }
    }
    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "configureInputTest" -> {
                    if (!debuggable) { result.notImplemented(); return }
                    val phase = call.argument<String>("phase")!!
                    require(phase in listOf("none", "picker", "writing", "verified", "committed"))
                    testPhase = phase; reachedTestPhase = null; result.success(null)
                }
                "inputTestStatus" -> {
                    if (!debuggable) { result.notImplemented(); return }
                    result.success(reachedTestPhase)
                }
                "inboundList" -> result.success(inbox.map { item ->
                    loadNames(item)
                    mapOf<String, Any?>("id" to item.id, "status" to item.status,
                    "count" to minOf(item.uris.size, InboundIntentPolicy.maximumItems),
                    "names" to (if (item.status == "choosing") item.names else emptyList<String?>()),
                    "attempt" to item.attempt, "error" to item.error) })
                "inboundChoose" -> {
                    val item = inbox.firstOrNull { it.id == call.argument<String>("id") } ?: throw InputFault("unavailable")
                    val index = call.argument<Int>("index") ?: -1
                    require(item.status == "choosing" && index in item.uris.indices)
                    item.nameLookup?.cancel()
                    item.selected = index; item.status = "waiting"; drainInbound(); changed(); result.success(null)
                }
                "inboundDismiss" -> {
                    val item = inbox.firstOrNull { it.id == call.argument<String>("id") }
                    if (item?.status == "importing") { result.error("busy", null, null); return }
                    item?.nameLookup?.cancel()
                    inbox.remove(item); changed(); result.success(null)
                }
                "inboundAcquireMany" -> {
                    val id = Store.id(call.argument<String>("batch")!!)
                    val limit = call.argument<Int>("limit") ?: 0
                    val item = inbox.firstOrNull { it.id == call.argument<String>("id") }
                    if (item == null) { result.error("unavailable", null, null); return }
                    // Resolve this exact still-live delivery before opening any handle.
                    // The app policy gates this explicit command; native also bounds it.
                    require(limit in 1..20)
                    if (item.status != "choosing") { result.error("unavailable", null, null); return }
                    if (item.uris.size > limit) { result.error("tooMany", null, null); return }
                    synchronized(owner) {
                        if (active != null || batchState != null) { result.error("busy", null, null); return }
                        val batch = BatchState(id, "files", limit, result, item)
                        item.nameLookup?.cancel()
                        batch.picking = false; batch.uris = item.uris.toList()
                        batchState = batch; item.status = "importing"
                        changed(); nextBatchItem(batch)
                    }
                }
                "acquireMany" -> {
                    val id = Store.id(call.argument<String>("batch")!!)
                    val kind = call.argument<String>("kind")!!
                    val limit = call.argument<Int>("limit")!!
                    require(kind in listOf("files", "photos") && limit in 1..20)
                    synchronized(owner) {
                        if (active != null || batchState != null) { result.error("busy", null, null); return }
                    }
                    val batch = BatchState(id, kind, limit, result)
                    val callback = object : MethodChannel.Result {
                        override fun success(result: Any?) { finishBatch(batch, canceled = true) }
                        override fun error(code: String, message: String?, details: Any?) { finishBatch(batch, canceled = code == "canceled", error = code.takeUnless { it == "canceled" }) }
                        override fun notImplemented() { finishBatch(batch, error = "failed") }
                    }
                    val state = Attempt(id, kind, callback); state.batchId = id
                    synchronized(owner) { batchState = batch; active = state; local = state }
                    try {
                        event(state, "choosing")
                        activity.startActivityForResult(Intent(activity, ImportPickerActivity::class.java)
                            .putExtra("attempt", id).putExtra("kind", kind).putExtra("limit", limit), PICK)
                    } catch (e: Exception) { worker.execute { fail(state, e) } }
                }
                "acquire" -> {
                    val id = Store.id(call.argument<String>("attempt")!!)
                    val kind = call.argument<String>("kind")!!
                    require(kind in listOf("files", "photos"))
                    val state = Attempt(id, kind, result)
                    synchronized(owner) {
                        if (active != null || batchState != null) { result.error("busy", null, null); return }
                        active = state; local = state
                    }
                    worker.execute {
                        try {
                            store.prepare(id, kind); state.ownsPending = true; state.check()
                            activity.runOnUiThread {
                                try {
                                    state.check()
                                    val intent = Intent(activity, ImportPickerActivity::class.java)
                                        .putExtra("attempt", state.id).putExtra("kind", kind)
                                    event(state, "choosing")
                                    activity.startActivityForResult(intent, PICK)
                                    worker.execute { try { testGate("picker", state.id) } catch (e: Exception) { fail(state, e) } }
                                } catch (e: Exception) { worker.execute { fail(state, e) } }
                            }
                        } catch (e: Exception) { fail(state, e) }
                    }
                }
                "cancelInput" -> {
                    val requested = call.argument<String>("attempt")
                    batchState?.takeIf { it.id == requested }?.canceled = true
                    val state = local?.takeIf { it.id == requested || it.batchId == requested }
                    if (state != null) {
                        cancel(state)
                        if (!state.copying) {
                            activity.finishActivity(PICK)
                            worker.execute { if (!state.copying) fail(state, InputFault("canceled")) }
                        }
                    }
                    result.success(null)
                }
                "recoverInputs" -> {
                    synchronized(owner) {
                        if (batchState != null || active != null && inbox.none { it.status == "importing" }) { result.error("busy", null, null); return }
                    }
                    val timing = StartupTiming.recovery(
                        activity.applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE != 0,
                        call.argument<Boolean>("startupTiming") == true
                    )
                    timing?.queued()
                    worker.execute {
                        timing?.started()
                        try {
                            val recovered = store.recover(timing)
                            timing?.finished()
                            activity.runOnUiThread { if (!closed) result.success(recovered) }
                        } catch (_: Exception) {
                            timing?.failed()
                            activity.runOnUiThread { if (!closed) result.error("failed", null, null) }
                        }
                    }
                }
                else -> result.notImplemented()
            }
        } catch (_: Exception) { result.error("failed", null, null) }
    }
    fun onActivityResult(code: Int, outcome: Int, data: Intent?): Boolean {
        if (code != PICK) return false
        val state = local ?: return true
        if (data?.getStringExtra("attempt") != state.id) return true
        if (state.finished.get()) return true
        val batch = batchState?.takeIf { it.id == state.batchId && it.picking }
        if (batch != null) {
            if (outcome != Activity.RESULT_OK || data == null) {
                worker.execute { fail(state, InputFault("canceled")) }; return true
            }
            val uris = mutableListOf<Uri>()
            if (data.clipData != null) {
                val clip = data.clipData!!
                for (index in 0 until minOf(clip.itemCount, 21)) uris.add(clip.getItemAt(index).uri ?: Uri.EMPTY)
            } else data.data?.let { uris.add(it) }
            state.finished.set(true)
            synchronized(owner) { if (active === state) active = null }
            if (local === state) local = null
            batch.picking = false
            if (uris.size > batch.limit) { finishBatch(batch, error = "tooMany"); return true }
            batch.uris = uris
            if (uris.isEmpty()) { finishBatch(batch, canceled = true); return true }
            nextBatchItem(batch)
            return true
        }
        val uri = data?.data
        if (outcome != Activity.RESULT_OK || uri == null || uri.scheme != "content") {
            worker.execute { fail(state, InputFault("canceled")) }; return true
        }
        state.copying = true
        worker.execute { copy(state, uri) }
        return true
    }
    private fun finishBatch(batch: BatchState, canceled: Boolean = false, error: String? = null) {
        if (batch.finished) return
        batch.finished = true
        synchronized(owner) { if (batchState === batch) batchState = null }
        batch.delivery?.let { inbox.remove(it); changed() }
        if (error != null) batch.callback.error(error, null, null)
        else batch.callback.success(mapOf("entries" to batch.entries.toList(), "canceled" to (canceled || batch.canceled)))
        inboundOwner?.drainInbound()
    }
    private fun nextBatchItem(batch: BatchState) {
        if (batch.finished) return
        if (batch.canceled || closed) {
            for (index in batch.entries.size until batch.uris.size)
                batch.entries.add(mapOf("index" to index, "status" to "canceled", "error" to "canceled"))
            finishBatch(batch, canceled = true); return
        }
        val index = batch.entries.size
        if (index >= batch.uris.size) { finishBatch(batch); return }
        val uri = batch.uris[index]
        if (uri.scheme != "content") {
            batch.entries.add(mapOf("index" to index, "status" to "failed", "error" to "unavailable"))
            nextBatchItem(batch); return
        }
        val id = java.util.UUID.randomUUID().toString()
        val callback = object : MethodChannel.Result {
            override fun success(result: Any?) {
                batch.entries.add(if (result == true) mapOf("index" to index, "status" to "staged", "attempt" to id)
                    else mapOf("index" to index, "status" to "canceled", "error" to "canceled"))
                nextBatchItem(batch)
            }
            override fun error(code: String, message: String?, details: Any?) {
                batch.entries.add(mapOf("index" to index, "status" to "failed", "error" to code))
                nextBatchItem(batch)
            }
            override fun notImplemented() { error("failed", null, null) }
        }
        val state = Attempt(id, batch.kind, callback); state.batchId = batch.id; state.copying = true
        synchronized(owner) { active = state; local = state }
        worker.execute {
            try { store.prepare(id, batch.kind); state.ownsPending = true; copy(state, uri) }
            catch (e: Exception) { fail(state, e) }
        }
    }
    /** No incoming URI or provider name is persisted. Unchosen items are never opened. */
    fun receiveInbound(intent: Intent?) {
        val uris = InboundIntentPolicy.candidates(intent) ?: return
        // Bound the live grant inbox. Fail visibly rather than silently selecting/skipping.
        val item = Delivery(java.util.UUID.randomUUID().toString(), uris)
        if (inbox.count { it.status in listOf("waiting", "choosing", "importing") } >= 4 ||
            !InboundIntentPolicy.accepts(item.uris)) {
            item.status = "failed"; item.error = "unavailable"
        }
        if (inbox.size >= 16) inbox.removeAll { it.status == "failed" }
        inbox.add(item)
        drainInbound(); changed()
    }
    private fun changed() { inboundEvents?.success(null) }
    /** One bounded, optional lookup per live delivery; list itself never reads providers. */
    private fun loadNames(item: Delivery) {
        if (closed || item.status != "choosing" || item.nameLookup != null) return
        val signal = CancellationSignal()
        val resolver = activity.applicationContext.contentResolver
        val uris = item.uris.take(InboundIntentPolicy.maximumItems)
        val lookup = InboundNameLookup(
            query = { canceled -> uris.map { uri ->
                if (canceled()) null else displayName(resolver, uri, signal)
            } },
            cancelQuery = { signal.cancel() },
            dispatch = { action -> nameHandler.post { action() } },
            deadline = { action ->
                val timeout = Runnable { action() }
                nameHandler.postDelayed(timeout, 1500)
                val removeTimeout: () -> Unit = { nameHandler.removeCallbacks(timeout) }
                removeTimeout
            },
            complete = { names ->
                if (!closed && inboundOwner === this && item.status == "choosing" && inbox.any { it === item }) {
                    item.names = names
                    changed()
                }
            },
        )
        item.nameLookup = lookup
        lookup.start()
    }
    /** Runs only on the metadata pool; names are display-only and never persisted. */
    private fun displayName(resolver: android.content.ContentResolver, uri: Uri, signal: CancellationSignal): String? = try {
        if (uri.scheme == "content") {
            resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null, signal)?.use {
                val column = it.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (it.moveToFirst() && column >= 0 && !it.isNull(column)) ProviderDisplayName.bounded(it.getString(column)) else null
            }
        } else ProviderDisplayName.bounded(uri.lastPathSegment)
    } catch (e: Exception) { null }
    private fun drainInbound() {
        if (closed || batchState != null) return
        val item = inbox.firstOrNull { it.status == "waiting" && it.selected != null } ?: return
        synchronized(owner) { if (active != null) return }
        val id = java.util.UUID.randomUUID().toString()
        val callback = object : MethodChannel.Result {
            override fun success(result: Any?) { item.status = if (result == true) "staged" else "failed"; if (result != true) item.error = "canceled"; inboundOwner?.changed(); inboundOwner?.drainInbound() }
            override fun error(code: String, message: String?, details: Any?) { item.status = "failed"; item.error = code; inboundOwner?.changed(); inboundOwner?.drainInbound() }
            override fun notImplemented() { error("failed", null, null) }
        }
        val state = Attempt(id, "files", callback)
        state.inbound = true
        synchronized(owner) { if (active != null) return; active = state; local = state }
        item.status = "importing"; item.attempt = id; state.copying = true; changed()
        worker.execute {
            try { store.prepare(id, "files"); state.ownsPending = true; copy(state, item.uris[item.selected!!]) }
            catch (e: Exception) { fail(state, e) }
        }
    }
    private fun cancel(state: Attempt) {
        synchronized(state.commit) { if (state.committed) return; state.canceled.set(true) }
        // A provider may block either callback. Neither runs on the UI thread
        // nor behind the copy's blocked read on the single worker.
        canceler.execute { try { state.signal.cancel() } catch (_: Exception) {} }
        canceler.execute { try { state.io?.close() } catch (_: Exception) {} }
    }
    private fun copy(state: Attempt, uri: Uri) {
        var operation = "query"
        try {
            state.check(); store.phase(state.id, "copying"); event(state, "waiting")
            val resolver = activity.contentResolver
            var displayName: String? = null
            val reported = try {
                resolver.query(uri, arrayOf(OpenableColumns.SIZE, OpenableColumns.DISPLAY_NAME), null, null, null, state.signal)?.use {
                    if (it.moveToFirst()) {
                        val nameColumn = it.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        if (nameColumn >= 0 && !it.isNull(nameColumn)) displayName = ProviderDisplayName.bounded(it.getString(nameColumn))
                        val sizeColumn = it.getColumnIndex(OpenableColumns.SIZE)
                        if (sizeColumn >= 0 && !it.isNull(sizeColumn)) it.getLong(sizeColumn).takeIf { n -> n > 0 } else null
                    } else null
                }
            } catch (e: SecurityException) { throw e } catch (_: Exception) { null }
            state.check()
            operation = "open"
            val granted = GrantedInput.open(resolver, uri, state.signal) ?: throw InputFault("unavailable")
            // Read the representation granted by the picker. The picker asks
            // for original format and does not opt into HDR transcoding.
            // getOriginalMediaFormatFileDescriptor is not valid for every
            // picker descriptor (including cloud/virtual media) and can reject
            // an otherwise readable selection with FileNotFoundException.
            val total = granted.bytes ?: reported
            operation = "copy"
            val source = granted.stream
            state.io = source
            source.use { input ->
                state.check()
                if (total != null && total > MAX_INPUT_BYTES) throw InputFault("tooLarge")
                StorageCapacity.require(activity.filesDir, total ?: 0)
                val target = File(store.pending(state.id), "source.media")
                val digest = MessageDigest.getInstance("SHA-256")
                var bytes = 0L; var last = 0L
                FileOutputStream(target).use { output ->
                    val buffer = ByteArray(256 * 1024)
                    while (true) {
                        state.check()
                        val count = input.read(buffer)
                        if (count < 0) break
                        // Bound actual bytes even when a provider omits or
                        // understates its length. Never write the excess chunk.
                        if (count.toLong() > MAX_INPUT_BYTES - bytes) throw InputFault("tooLarge")
                        StorageCapacity.require(activity.filesDir, count.toLong())
                        StorageIoGate.beforeWrite(activity, "input", state.id, bytes)
                        output.write(buffer, 0, count); digest.update(buffer, 0, count); bytes += count
                        if (bytes == count.toLong()) { output.fd.sync(); testGate("writing", state.id) }
                        val now = System.nanoTime()
                        if (now - last > 50_000_000) { last = now; event(state, "copying", bytes, total) }
                    }
                    output.fd.sync()
                }
                if (bytes <= 0 || total != null && bytes != total) throw InputFault("changed")
                state.check(); event(state, "verifying", bytes, total)
                val sha = Store.hex(digest.digest())
                if (Store.digest(target) != Pair(bytes, sha)) throw InputFault("verificationFailed")
                val receipt = JSONObject().put("schemaVersion", 1).put("attempt", state.id).put("kind", state.kind)
                    .put("file", "source.media").put("bytes", bytes).put("sha256", sha)
                // Private presentation metadata only; never a path or log field.
                displayName?.let { receipt.put("displayName", it) }
                Store.write(File(store.pending(state.id), "input.json"), receipt)
                testGate("verified", state.id)
                synchronized(state.commit) {
                    state.check()
                    check(!store.committed(state.id).exists())
                    check(store.pending(state.id).renameTo(store.committed(state.id)))
                    state.committed = true
                }
                testGate("committed", state.id)
                // The directory receipt wins if this separate record lags.
                try { store.phase(state.id, "staged") } catch (_: Exception) {}
                finish(state, true, null)
            }
        } catch (e: Exception) {
            if (activity.applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE != 0)
                android.util.Log.d("InputAcquisition", "$operation: ${e.javaClass.simpleName}")
            fail(state, e)
        }
        finally { state.io = null }
    }
    private fun fail(state: Attempt, error: Exception) {
        StorageIoGate.failed(activity, "input", state.id, error)
        if (state.finished.get()) return
        if (state.committed) { finish(state, true, null); return }
        val category = when {
            state.canceled.get() -> "canceled"
            error is InputFault -> error.category
            error is StorageFault -> error.category
            else -> StorageCapacity.fileError(error, "unavailable")
        }
        if (state.ownsPending) {
            try { store.removePending(state.id) } catch (_: Exception) {}
            try { store.phase(state.id, if (category == "canceled") "canceled" else "failed", category) } catch (_: Exception) {}
        }
        finish(state, false, category.takeUnless { it == "canceled" })
    }
    private fun finish(state: Attempt, staged: Boolean, error: String?) {
        if (!state.finished.compareAndSet(false, true)) return
        synchronized(owner) { if (active === state) active = null }
        activity.runOnUiThread {
            if (local === state) local = null
            if (!closed || state.inbound || state.batchId != null) {
                if (error == null) state.callback.success(staged) else state.callback.error(error, null, null)
                drainInbound()
            }
        }
    }
    fun close() {
        closed = true; events = null; inboundEvents = null
        inbox.forEach { it.nameLookup?.cancel(); it.nameLookup = null }
        batchState?.canceled = true
        if (inboundOwner === this) inboundOwner = null
        inbox.filter { it.status in listOf("waiting", "choosing") }.forEach { it.status = "failed"; it.error = "unavailable" }
        local?.let { state -> cancel(state); if (!state.copying) worker.execute { fail(state, InputFault("canceled")) } }
    }

    private class Store(private val root: File) {
        companion object {
            fun id(id: String): String { require(id.matches(Regex("[A-Za-z0-9-]{8,120}"))); return id }
            fun hex(bytes: ByteArray) = bytes.joinToString("") { "%02x".format(it) }
            fun digest(file: File): Pair<Long, String> {
                val sha = MessageDigest.getInstance("SHA-256"); var bytes = 0L
                file.inputStream().use { input -> val buffer = ByteArray(256 * 1024)
                    while (true) { val n = input.read(buffer); if (n < 0) break; sha.update(buffer, 0, n); bytes += n }
                }
                return Pair(bytes, hex(sha.digest()))
            }
            fun write(file: File, value: JSONObject) {
                val temp = File(file.path + ".tmp")
                require(!Files.isSymbolicLink(file.toPath()) && !Files.isSymbolicLink(temp.toPath()))
                try {
                    FileOutputStream(temp).use { it.write(value.toString().toByteArray(Charsets.UTF_8)); it.fd.sync() }
                    android.system.Os.rename(temp.path, file.path)
                } catch (error: Exception) {
                    try { if (!Files.isSymbolicLink(temp.toPath()) && temp.isFile) Files.delete(temp.toPath()) } catch (_: Exception) {}
                    throw error
                }
            }
        }
        private fun directory(name: String): File = StorageCapacity.directory(File(root, name))
        fun pending(id: String) = File(directory("inputs"), "pending-import-${Store.id(id)}").also { require(!Files.isSymbolicLink(it.toPath())) }
        fun committed(id: String) = File(directory("inputs"), "import-${Store.id(id)}").also { require(!Files.isSymbolicLink(it.toPath())) }
        private fun record(id: String) = File(directory("input-attempts"), "${Store.id(id)}.json")
        fun removePending(id: String) {
            val path = pending(id).toPath()
            if (!Files.exists(path, java.nio.file.LinkOption.NOFOLLOW_LINKS)) return
            Files.walkFileTree(path, object : java.nio.file.SimpleFileVisitor<java.nio.file.Path>() {
                override fun visitFile(file: java.nio.file.Path, attrs: java.nio.file.attribute.BasicFileAttributes): java.nio.file.FileVisitResult {
                    Files.delete(file); return java.nio.file.FileVisitResult.CONTINUE
                }
                override fun postVisitDirectory(dir: java.nio.file.Path, error: IOException?): java.nio.file.FileVisitResult {
                    if (error != null) throw error
                    Files.delete(dir); return java.nio.file.FileVisitResult.CONTINUE
                }
            })
        }
        fun prepare(id: String, kind: String) {
            check(!record(id).exists() && !committed(id).exists() && !pending(id).exists())
            write(record(id), JSONObject().put("schemaVersion", 1).put("attempt", id).put("kind", kind).put("phase", "choosing"))
            android.system.Os.mkdir(pending(id).path, 448)
        }
        fun phase(id: String, phase: String, error: String? = null) {
            val value = read(record(id)); value.put("phase", phase); value.put("error", error ?: JSONObject.NULL)
            write(record(id), value)
        }
        private fun read(file: File): JSONObject {
            require(!Files.isSymbolicLink(file.toPath()) && file.length() <= 4096)
            return JSONObject(file.readText()).also { require(it.getInt("schemaVersion") == 1) }
        }
        fun recover(timing: StartupTiming? = null): Map<String, Any> {
            val attempts = mutableListOf<String>(); var interrupted = 0; var warnings = 0
            for (temp in directory("input-attempts").listFiles().orEmpty()) {
                if (!temp.name.matches(Regex("[A-Za-z0-9-]{8,120}\\.json\\.tmp"))) continue
                try {
                    require(Files.isRegularFile(temp.toPath(), java.nio.file.LinkOption.NOFOLLOW_LINKS))
                    Files.delete(temp.toPath())
                } catch (_: Exception) { warnings++ }
            }
            for (record in directory("input-attempts").listFiles().orEmpty()) {
                if (record.extension != "json") continue
                try {
                    val id = id(record.nameWithoutExtension); val value = read(record)
                    require(value.getString("attempt") == id)
                    require(value.getString("kind") in listOf("files", "photos") && value.getString("phase") in
                        listOf("choosing", "copying", "staged", "canceled", "failed", "interrupted"))
                    val candidate = committed(id)
                    if (candidate.exists()) {
                        val receipt = read(File(candidate, "input.json")); val source = File(candidate, "source.media")
                        require(!Files.isSymbolicLink(source.toPath()) && source.isFile)
                        require(receipt.getString("attempt") == id && receipt.getString("kind") == value.getString("kind") &&
                            receipt.getString("file") == "source.media" && digest(source) == Pair(receipt.getLong("bytes"), receipt.getString("sha256")) && receipt.getLong("bytes") > 0)
                        timing?.verified(receipt.getLong("bytes"))
                        attempts.add(id)
                        if (value.getString("phase") != "staged") phase(id, "staged")
                    } else {
                        // Reclaim only this unpublished private copy before a
                        // metadata allocation; a full disk must not block cleanup.
                        removePending(id)
                        if (value.getString("phase") in listOf("choosing", "copying", "staged")) { phase(id, "interrupted"); interrupted++ }
                    }
                } catch (_: Exception) { warnings++ }
            }
            return mapOf("attempts" to attempts, "interrupted" to interrupted, "retainedWarnings" to warnings)
        }
    }
}
