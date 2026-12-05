package com.example.video_converter

import android.os.StatFs
import android.system.ErrnoException
import android.system.OsConstants
import java.io.File

internal class StorageFault(val category: String) : Exception()
internal object StorageCapacity {
    const val RESERVE = 16L * 1024 * 1024
    fun available(directory: File): Long = try {
        require(directory.isDirectory)
        StatFs(directory.path).availableBytes.also { require(it >= 0) }
    } catch (_: Exception) { throw StorageFault("storageUnavailable") }
    fun require(directory: File, bytes: Long = 0) {
        val available = available(directory)
        if (bytes < 0 || available < RESERVE || bytes > available - RESERVE)
            throw StorageFault("insufficientStorage")
    }
    // Inspect native causes before Java's broad FileNotFoundException wrapper.
    // An opaque provider exception stays unavailable; never parse its message.
    fun fileError(error: Throwable, missing: String): String = when {
        isFull(error) -> "insufficientStorage"
        error is SecurityException || hasErrno(error, intArrayOf(OsConstants.EACCES, OsConstants.EPERM)) -> "permissionDenied"
        error is java.io.FileNotFoundException || hasErrno(error, intArrayOf(OsConstants.ENOENT, OsConstants.ENOTDIR)) -> missing
        else -> "failed"
    }
    fun directory(directory: File): File {
        require(!java.nio.file.Files.isSymbolicLink(directory.toPath()))
        if (!directory.isDirectory) {
            try { android.system.Os.mkdir(directory.path, 448) } // 0700
            catch (error: ErrnoException) {
                if (error.errno != OsConstants.EEXIST || !directory.isDirectory || java.nio.file.Files.isSymbolicLink(directory.toPath())) throw error
            }
        }
        check(directory.isDirectory && !java.nio.file.Files.isSymbolicLink(directory.toPath()))
        return directory
    }
    fun isFull(error: Throwable): Boolean = hasErrno(error, intArrayOf(OsConstants.ENOSPC))
    private fun hasErrno(error: Throwable, codes: IntArray): Boolean {
        var cause: Throwable? = error
        repeat(8) {
            val current = cause ?: return false
            if (current is ErrnoException && current.errno in codes) return true
            cause = current.cause.takeUnless { it === current }
        }
        return false
    }

}


/** Explicit Debug-only timing control. No injected I/O errors or capacity. */
internal object StorageIoGate {
    private var kind: String? = null
    private var attempt: String? = null
    private var held = false
    @Synchronized fun configure(context: android.content.Context, operation: String, id: String) {
        require(context.applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE != 0)
        require(operation in listOf("input", "export") && id.matches(Regex("[A-Za-z0-9-]{8,120}")))
        kind = operation; attempt = id; held = false
    }
    private fun directory(context: android.content.Context) = File(context.cacheDir, "phase0-storage-harness").also { check(it.isDirectory) }
    private fun write(context: android.content.Context, name: String, value: org.json.JSONObject) {
        val file = File(directory(context), name + ".json")
        val temp = File(file.path + ".next")
        temp.outputStream().use { it.write(value.toString().toByteArray(Charsets.UTF_8)); it.fd.sync() }
        android.system.Os.rename(temp.path, file.path)
    }
    fun beforeWrite(context: android.content.Context, operation: String, id: String, copied: Long, flush: () -> Unit = {}) {
        synchronized(this) {
            if (kind != operation || attempt != id || held || copied <= 0) return
            held = true
        }
        flush()
        write(context, "io-gate", org.json.JSONObject().put("kind", operation).put("attempt", id)
            .put("pid", android.os.Process.myPid()).put("copied", copied).put("held", true))
        val release = File(directory(context), "io-release.json")
        val deadline = android.os.SystemClock.elapsedRealtime() + 45_000
        while (android.os.SystemClock.elapsedRealtime() < deadline) {
            val value = try { org.json.JSONObject(release.readText()) } catch (_: Exception) { null }
            if (value?.optString("attempt") == id) return
            Thread.sleep(25)
        }
        throw java.io.IOException("Storage qualification timing gate expired")
    }
    fun failed(context: android.content.Context, operation: String, id: String, error: Throwable) {
        synchronized(this) { if (kind != operation || attempt != id || !held) return }
        try { write(context, "io-failure", org.json.JSONObject().put("kind", operation).put("attempt", id)
            .put("nativeEnospc", StorageCapacity.isFull(error)).put("syntheticStorageFault", error is StorageFault)) }
        catch (_: Exception) { /* Evidence failure must not replace the actual error. */ }
    }
}
