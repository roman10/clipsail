package com.example.video_converter

import android.app.Activity
import android.content.ContentProvider
import android.content.ContentResolver
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.res.AssetFileDescriptor
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.os.CancellationSignal
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TestWatcher
import org.junit.runner.Description
import org.junit.runner.RunWith
import java.io.File
import java.io.FileDescriptor
import java.nio.ByteBuffer
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/** Runs the real native copy/receipt/failure path in a newly owned private test
 * root with Android AssetFileDescriptor/pipe APIs. No app UI, external grant,
 * conversion, existing private input, or registered provider is modified. */
@RunWith(AndroidJUnit4::class)
class AssetRangeInputTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private lateinit var root: File
    private lateinit var platform: InputPlatform
    private var delivery: String? = null
    private var writer: Thread? = null
    private var releaseWriter: CountDownLatch? = null
    @Volatile private var readDescriptor: FileDescriptor? = null
    private lateinit var priorFiles: Map<String, ByteArray>
    private var teardownVerified = false
    @get:Rule val retainedFailure = object : TestWatcher() {
        override fun succeeded(description: Description) {
            check(teardownVerified)
            check(root.name.startsWith("asset-range-native-") &&
                root.canonicalFile.parentFile == instrumentation.targetContext.cacheDir.canonicalFile)
            check(root.deleteRecursively()) // Only after the entire test and teardown passed.
        }
        override fun failed(error: Throwable, description: Description) {
            // The newly owned root remains as the exact failed observation.
        }
    }
    private val payload = ByteArray(96 * 1024) { (it * 37 + 11).toByte() }
    private val uri = Uri.parse("content://owned.asset-range.test/source")
    private val messenger = object : BinaryMessenger {
        override fun send(channel: String, message: ByteBuffer?) = Unit
        override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) = Unit
        override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) = Unit
    }

    private class CopyActivity(context: Context, private val owned: File,
                               private val resolver: ContentResolver) : Activity() {
        init { attachBaseContext(context) }
        override fun getFilesDir() = owned
        override fun getContentResolver() = resolver
    }
    private class Provider(private val reported: Long?,
                           private val open: (CancellationSignal?) -> AssetFileDescriptor) : ContentProvider() {
        override fun onCreate() = true
        override fun getType(uri: Uri) = "video/mp4"
        override fun query(uri: Uri, projection: Array<out String>?, selection: String?,
                           args: Array<out String>?, order: String?): Cursor {
            val columns = projection ?: arrayOf(OpenableColumns.SIZE, OpenableColumns.DISPLAY_NAME)
            return MatrixCursor(columns).apply {
                addRow(columns.map { when (it) {
                    OpenableColumns.SIZE -> reported
                    OpenableColumns.DISPLAY_NAME -> "Owned range fixture.mp4"
                    else -> null
                } }.toTypedArray<Any?>())
            }
        }
        override fun openAssetFile(uri: Uri, mode: String) = openAssetFile(uri, mode, null)
        override fun openAssetFile(uri: Uri, mode: String, signal: CancellationSignal?): AssetFileDescriptor {
            check(mode == "r"); return open(signal)
        }
        override fun insert(uri: Uri, values: ContentValues?): Uri = throw UnsupportedOperationException()
        override fun delete(uri: Uri, selection: String?, args: Array<out String>?): Int = throw UnsupportedOperationException()
        override fun update(uri: Uri, values: ContentValues?, selection: String?, args: Array<out String>?): Int = throw UnsupportedOperationException()
    }

    @Before fun ownedRoot() {
        root = File(instrumentation.targetContext.cacheDir, "asset-range-native-${UUID.randomUUID()}")
        check(!root.exists() && root.mkdirs())
        File(root, "prior-result.bin").writeBytes(byteArrayOf(7, 3, 1))
        val prior = File(root, "inputs/import-prior-kept").apply { check(mkdirs()) }
        File(prior, "source.media").writeBytes(byteArrayOf(7, 3, 1))
        File(prior, "input.json").writeText("""{"schemaVersion":1,"attempt":"prior-kept","kind":"files","file":"source.media","bytes":3,"sha256":"${hash(byteArrayOf(7, 3, 1))}"}""")
        priorFiles = root.walkTopDown().filter { it.isFile }.associate { it.relativeTo(root).path to it.readBytes() }
    }
    @After fun drainOwnedHandlesAndVerifyPriorFacts() {
        val errors = mutableListOf<Throwable>()
        fun attempt(block: () -> Unit) { try { block() } catch (error: Throwable) { errors.add(error) } }
        // Always cancel before releasing a failed test's synthetic provider wait.
        // Every independent drain still runs if an earlier one fails.
        if (::platform.isInitialized) attempt { instrumentation.runOnMainSync { platform.close() } }
        releaseWriter?.countDown()
        if (::platform.isInitialized) attempt {
            val doneBy = System.nanoTime() + TimeUnit.SECONDS.toNanos(5)
            while (inbox().any { it["status"] == "importing" } && System.nanoTime() < doneBy) Thread.sleep(10)
            check(inbox().none { it["status"] == "importing" })
            delivery?.let { call("inboundDismiss", mapOf("id" to it)) }
        }
        attempt { writer?.join(5_000); check(writer?.isAlive != true) }
        attempt {
            val closedBy = System.nanoTime() + TimeUnit.SECONDS.toNanos(5)
            while (readDescriptor?.valid() == true && System.nanoTime() < closedBy) Thread.sleep(10)
            check(readDescriptor?.valid() != true)
        }
        if (::priorFiles.isInitialized) attempt {
            for ((path, bytes) in priorFiles) assertArrayEquals(path, bytes, File(root, path).readBytes())
        }
        if (errors.isNotEmpty()) throw AssertionError("Owned native fixture did not drain; root retained", errors.first())
        teardownVerified = true
    }
    private fun begin(reported: Long?, open: (CancellationSignal?) -> AssetFileDescriptor) {
        val resolver = ContentResolver.wrap(Provider(reported) { signal ->
            open(signal).also { readDescriptor = it.parcelFileDescriptor.fileDescriptor }
        })
        instrumentation.runOnMainSync {
            platform = InputPlatform(CopyActivity(instrumentation.targetContext, root, resolver), messenger)
        }
        check(inbox().isEmpty()) // Never consume another delivery in this test process.
        instrumentation.runOnMainSync {
            platform.receiveInbound(Intent(Intent.ACTION_SEND).setType("video/mp4")
                .putExtra(Intent.EXTRA_STREAM, uri).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION))
        }
        delivery = inbox().single()["id"] as String
    }
    private fun call(method: String, arguments: Map<String, Any?>? = null): Any? {
        var value: Any? = null
        instrumentation.runOnMainSync {
            platform.onMethodCall(MethodCall(method, arguments), object : MethodChannel.Result {
                override fun success(result: Any?) { value = result }
                override fun error(code: String, message: String?, details: Any?) { throw AssertionError(code) }
                override fun notImplemented() { throw AssertionError(method) }
            })
        }
        return value
    }
    @Suppress("UNCHECKED_CAST")
    private fun inbox() = call("inboundList") as List<Map<String, Any?>>
    private fun finished(): Map<String, Any?> {
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(10)
        while (System.nanoTime() < deadline) {
            val item = inbox().single()
            if (item["status"] in listOf("staged", "failed")) return item
            Thread.sleep(10)
        }
        throw AssertionError("Real copy did not finish/drain")
    }
    private fun backing(prefix: ByteArray, body: ByteArray, suffix: ByteArray): File =
        File(root, "backing.bin").also { it.writeBytes(prefix + body + suffix) }
    private fun assertStaged(item: Map<String, Any?>, expected: ByteArray) {
        assertEquals("staged", item["status"])
        val attempt = item["attempt"] as String
        val committed = File(root, "inputs/import-$attempt")
        assertArrayEquals(expected, File(committed, "source.media").readBytes())
        val receipt = JSONObject(File(committed, "input.json").readText())
        assertEquals(expected.size.toLong(), receipt.getLong("bytes"))
        assertEquals(hash(expected), receipt.getString("sha256"))
        assertEquals(attempt, receipt.getString("attempt"))
        assertNoPending()
    }
    private fun assertNoPending() {
        assertFalse(File(root, "inputs").listFiles().orEmpty().any { it.name.startsWith("pending-import-") })
        for ((path, bytes) in priorFiles) assertArrayEquals(path, bytes, File(root, path).readBytes())
    }
    private fun hash(bytes: ByteArray) = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

    @Test fun finiteRangeUsesOffsetLengthInsteadOfBackingFileSizeOrReportedSize() {
        val prefix = ByteArray(257) { 91 }; val file = backing(prefix, payload, ByteArray(509) { 92 })
        val original = file.readBytes()
        begin(file.length()) { AssetFileDescriptor(ParcelFileDescriptor.open(file,
            ParcelFileDescriptor.MODE_READ_ONLY), prefix.size.toLong(), payload.size.toLong()) }
        assertStaged(finished(), payload)
        assertArrayEquals(original, file.readBytes())
    }
    @Test fun wholeFileUnknownDeclaredLengthPreservesDescriptorStatSize() {
        val file = backing(byteArrayOf(), payload, byteArrayOf())
        begin(1L) { AssetFileDescriptor(ParcelFileDescriptor.open(file,
            ParcelFileDescriptor.MODE_READ_ONLY), 0, AssetFileDescriptor.UNKNOWN_LENGTH) }
        assertStaged(finished(), payload)
    }
    @Test fun unknownLengthReliablePipeStagesExactReturnedBytes() {
        begin(payload.size.toLong()) {
            val pipe = ParcelFileDescriptor.createReliablePipe()
            writer = Thread {
                ParcelFileDescriptor.AutoCloseOutputStream(pipe[1]).use { it.write(payload) }
            }.also { it.start() }
            AssetFileDescriptor(pipe[0], 0, AssetFileDescriptor.UNKNOWN_LENGTH)
        }
        assertStaged(finished(), payload)
    }
    @Test fun truncatedFiniteRangeFailsAndRemovesOnlyItsPendingCopy() {
        val prefix = ByteArray(257) { 91 }; val file = backing(prefix, payload, byteArrayOf())
        begin(file.length()) { AssetFileDescriptor(ParcelFileDescriptor.open(file,
            ParcelFileDescriptor.MODE_READ_ONLY), prefix.size.toLong(), payload.size.toLong() + 17) }
        val item = finished(); assertEquals("failed", item["status"]); assertEquals("changed", item["error"])
        assertNoPending()
        assertFalse(File(root, "inputs/import-${item["attempt"]}").exists())
        val attempt = JSONObject(File(root, "input-attempts/${item["attempt"]}.json").readText())
        assertEquals("failed", attempt.getString("phase")); assertEquals("changed", attempt.getString("error"))
    }
    @Test fun cancellationSignalsProviderClosesReadAndDrainsPendingCopy() {
        val wrote = CountDownLatch(1); val released = CountDownLatch(1); val canceled = CountDownLatch(1)
        releaseWriter = released
        begin(null) { signal ->
            val pipe = ParcelFileDescriptor.createReliablePipe()
            signal!!.setOnCancelListener {
                canceled.countDown(); released.countDown()
                try { pipe[1].closeWithError("Owned synthetic cancellation") } catch (_: Exception) {}
            }
            writer = Thread {
                try {
                    ParcelFileDescriptor.AutoCloseOutputStream(pipe[1]).use {
                        it.write(payload, 0, 4096); wrote.countDown(); released.await(5, TimeUnit.SECONDS)
                    }
                } catch (_: Exception) {}
            }.also { it.start() }
            AssetFileDescriptor(pipe[0], 0, AssetFileDescriptor.UNKNOWN_LENGTH)
        }
        assertTrue(wrote.await(5, TimeUnit.SECONDS))
        val attempt = inbox().single()["attempt"] as String
        call("cancelInput", mapOf("attempt" to attempt))
        val item = finished(); assertEquals("failed", item["status"]); assertEquals("canceled", item["error"])
        assertTrue(canceled.await(5, TimeUnit.SECONDS)); writer!!.join(5_000); assertFalse(writer!!.isAlive)
        assertNoPending(); assertFalse(File(root, "inputs/import-$attempt").exists())
        assertEquals("canceled", JSONObject(File(root, "input-attempts/$attempt.json").readText()).getString("phase"))
    }
}
