package com.example.video_converter

import android.database.Cursor
import android.database.MatrixCursor
import android.os.CancellationSignal
import android.os.ParcelFileDescriptor
import android.provider.DocumentsContract.Document
import android.provider.DocumentsContract.Root
import android.provider.DocumentsProvider
import java.io.File
import java.io.FileNotFoundException
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicBoolean

/** Debug-only synthetic provider. It is not evidence of cloud-provider support. */
class InputTestDocumentsProvider : DocumentsProvider() {
    private val canceled = AtomicInteger()
    private val cases = linkedMapOf("local" to "01 Local video.mp4", "unknown" to "02 Unknown length.mp4",
        "slow" to "03 Slow stream.mp4", "denied" to "04 Access revoked.mp4", "missing" to "05 Unavailable.mp4",
        "short" to "06 Short read.mp4", "recovery" to "07 Recovery video.mp4", "audio" to "08 Local audio.wav", "silent" to "09 Silent video.mp4",
        "limit-known-over" to "10 Known oversized.mp4", "limit-unknown-over" to "11 Unknown oversized.mp4",
        "limit-exact" to "12 Exact limit.mp4", "limit-understated" to "13 Understated oversized.mp4")
    private val columns = arrayOf(Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME,
        Document.COLUMN_MIME_TYPE, Document.COLUMN_FLAGS, Document.COLUMN_SIZE)
    override fun onCreate() = true
    private fun fixture(recovery: Boolean = false): File {
        val file = File(context!!.cacheDir, if (recovery) "input-provider-recovery.mp4" else "input-provider-fixture.mp4")
        if (!file.exists()) context!!.assets.open("flutter_assets/assets/fixtures/${if (recovery) "uhd.mp4" else "landscape.mp4"}").use { source ->
            file.outputStream().use { source.copyTo(it) }
        }
        return file
    }
    private fun extraFixture(id: String): File {
        require(id in listOf("audio", "silent"))
        val name = if (id == "audio") "tone.wav" else "silent.mp4"
        return File(context!!.cacheDir, "input-provider-$name").also { file ->
            if (!file.exists()) context!!.assets.open("flutter_assets/assets/fixtures/$name").use { source ->
                file.outputStream().use { source.copyTo(it) }
            }
        }
    }
    private fun storageRoot() = File(context!!.cacheDir, "phase0-storage-destination").also { check(it.isDirectory || it.mkdirs()) }
    private fun storageFile(id: String): File {
        require(id.startsWith("storage-file-"))
        val name = id.removePrefix("storage-file-")
        require(name.matches(Regex("Converted-[A-Za-z0-9-]{8,120}\\.mp4")))
        return File(storageRoot(), name).also { require(!java.nio.file.Files.isSymbolicLink(it.toPath())) }
    }
    override fun queryRoots(projection: Array<out String>?): Cursor {
        val result = MatrixCursor(projection ?: arrayOf(Root.COLUMN_ROOT_ID, Root.COLUMN_DOCUMENT_ID,
            Root.COLUMN_TITLE, Root.COLUMN_FLAGS, Root.COLUMN_MIME_TYPES))
        result.newRow().apply {
            add(Root.COLUMN_ROOT_ID, "synthetic"); add(Root.COLUMN_DOCUMENT_ID, "root")
            add(Root.COLUMN_TITLE, "Converter test media"); add(Root.COLUMN_FLAGS, Root.FLAG_LOCAL_ONLY)
            add(Root.COLUMN_MIME_TYPES, "video/mp4\naudio/wav")
        }
        result.newRow().apply {
            add(Root.COLUMN_ROOT_ID, "storage"); add(Root.COLUMN_DOCUMENT_ID, "storage-root")
            add(Root.COLUMN_TITLE, "Converter storage exports")
            add(Root.COLUMN_FLAGS, Root.FLAG_LOCAL_ONLY or Root.FLAG_SUPPORTS_CREATE)
            add(Root.COLUMN_MIME_TYPES, "video/mp4")
        }
        return result
    }
    private fun row(result: MatrixCursor, id: String) {
        if (id == "storage-root" || id.startsWith("storage-file-")) {
            val file = if (id == "storage-root") null else storageFile(id)
            result.newRow().apply {
                add(Document.COLUMN_DOCUMENT_ID, id)
                add(Document.COLUMN_DISPLAY_NAME, file?.name ?: "Converter storage exports")
                add(Document.COLUMN_MIME_TYPE, if (file == null) Document.MIME_TYPE_DIR else "video/mp4")
                add(Document.COLUMN_FLAGS, if (file == null) Document.FLAG_DIR_SUPPORTS_CREATE else Document.FLAG_SUPPORTS_WRITE or Document.FLAG_SUPPORTS_DELETE)
                add(Document.COLUMN_SIZE, file?.length())
            }
            return
        }
        result.newRow().apply {
            add(Document.COLUMN_DOCUMENT_ID, id)
            add(Document.COLUMN_DISPLAY_NAME, if (id == "root") "Converter test media" else cases[id] ?: throw FileNotFoundException())
            add(Document.COLUMN_MIME_TYPE, if (id == "root") Document.MIME_TYPE_DIR else if (id == "audio") "audio/wav" else "video/mp4")
            add(Document.COLUMN_FLAGS, 0)
            add(Document.COLUMN_SIZE, when (id) {
                "limit-known-over" -> 500_000_001L
                "limit-unknown-over" -> null
                "limit-exact" -> 500_000_000L
                "limit-understated" -> 1L
                "root", "unknown", "slow" -> null
                "audio", "silent" -> extraFixture(id).length()
                else -> fixture(id == "recovery").length()
            })
        }
    }
    override fun queryDocument(documentId: String, projection: Array<out String>?): Cursor =
        MatrixCursor(projection ?: columns).also { row(it, documentId) }
    override fun queryChildDocuments(parentDocumentId: String, projection: Array<out String>?, sortOrder: String?): Cursor =
        MatrixCursor(projection ?: columns).also { cursor ->
            if (parentDocumentId == "storage-root") storageRoot().listFiles().orEmpty()
                .filter { it.isFile && it.name.matches(Regex("Converted-[A-Za-z0-9-]{8,120}\\.mp4")) }
                .forEach { row(cursor, "storage-file-" + it.name) }
            else { require(parentDocumentId == "root"); cases.keys.forEach { row(cursor, it) } }
        }
    override fun createDocument(parentDocumentId: String, mimeType: String, displayName: String): String {
        require(parentDocumentId == "storage-root" && mimeType == "video/mp4")
        val id = "storage-file-" + displayName
        check(storageFile(id).createNewFile())
        return id
    }
    override fun deleteDocument(documentId: String) { check(storageFile(documentId).delete()) }
    override fun openDocument(documentId: String, mode: String, signal: CancellationSignal?): ParcelFileDescriptor {
        if (documentId.startsWith("storage-file-")) {
            require(mode in listOf("r", "w", "wt"))
            return ParcelFileDescriptor.open(storageFile(documentId), if (mode == "r") ParcelFileDescriptor.MODE_READ_ONLY else ParcelFileDescriptor.MODE_WRITE_ONLY or ParcelFileDescriptor.MODE_TRUNCATE)
        }
        require(mode == "r")
        val opens = File(context!!.filesDir, "input-provider-opens.txt")
        opens.writeText(((opens.takeIf { it.exists() }?.readText()?.toIntOrNull() ?: 0) + 1).toString())
        if (documentId == "denied") throw SecurityException()
        if (documentId == "missing") throw FileNotFoundException()
        if (documentId in listOf("audio", "silent")) return ParcelFileDescriptor.open(extraFixture(documentId), ParcelFileDescriptor.MODE_READ_ONLY)
        if (documentId == "local") return ParcelFileDescriptor.open(fixture(), ParcelFileDescriptor.MODE_READ_ONLY)
        if (documentId == "recovery") return ParcelFileDescriptor.open(fixture(true), ParcelFileDescriptor.MODE_READ_ONLY)
        val (read, write) = ParcelFileDescriptor.createPipe()
        val recorded = AtomicBoolean()
        fun interrupted() {
            if (recorded.compareAndSet(false, true)) {
                canceled.incrementAndGet()
                File(context!!.filesDir, "input-provider-cancellations.txt").writeText(canceled.get().toString())
            }
        }
        signal?.setOnCancelListener {
            interrupted()
            try { write.close() } catch (_: Exception) {}
        }
        Thread {
            try {
                ParcelFileDescriptor.AutoCloseOutputStream(write).use { output ->
                    val data = fixture().readBytes()
                    if (documentId.startsWith("limit-")) {
                        // A bounded generated representation, never a personal
                        // file. Pipes keep descriptor length unknown so query
                        // metadata and actual bytes exercise separate guards.
                        val length = when (documentId) {
                            "limit-known-over" -> data.size.toLong()
                            "limit-exact" -> 500_000_000L
                            else -> 500_000_001L
                        }
                        output.write(data)
                        var remaining = length - data.size
                        val zeros = ByteArray(64 * 1024)
                        while (remaining > 0) {
                            if (signal?.isCanceled == true) return@Thread
                            val count = minOf(remaining, zeros.size.toLong()).toInt()
                            output.write(zeros, 0, count); remaining -= count
                        }
                    }
                    else if (documentId == "short") output.write(data, 0, data.size / 2)
                    else if (documentId == "unknown") output.write(data)
                    else {
                        repeat(40) {
                            for (offset in data.indices step 4096) {
                                if (signal?.isCanceled == true) return@Thread
                                output.write(data, offset, minOf(4096, data.size - offset))
                                Thread.sleep(100)
                            }
                        }
                    }
                }
            } catch (_: Exception) { interrupted(); try { write.close() } catch (_: Exception) {} }
        }.start()
        return read
    }
}
