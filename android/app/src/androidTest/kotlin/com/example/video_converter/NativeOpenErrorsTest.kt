package com.example.video_converter

import android.os.ParcelFileDescriptor
import android.os.Process
import android.os.StatFs
import android.os.SystemClock
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.io.FileNotFoundException
import java.io.FileOutputStream

/** Real native opens on an inode-bounded mount. No errno/capacity injection. */
@RunWith(AndroidJUnit4::class)
class NativeOpenErrorsTest {
    @Test fun classifyActualKernelOpenFailuresWithoutLosingPriorBytes() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val control = File(context.cacheDir, "phase0-native-open-errors").apply { mkdirs() }
        val volume = File(control, "volume").apply { mkdirs() }
        val run = "${SystemClock.elapsedRealtimeNanos()}-${Process.myPid()}"
        fun write(name: String, value: JSONObject) {
            val target = File(control, "$name.json"); val temp = File(target.path + ".next")
            temp.outputStream().use { it.write(value.toString().toByteArray()); it.fd.sync() }
            Os.rename(temp.path, target.path)
        }
        write("bootstrap", JSONObject().put("pid", Process.myPid()).put("run", run).put("volume", volume.path))
        val deadline = SystemClock.elapsedRealtime() + 45_000
        while (true) {
            val arm = try { JSONObject(File(control, "arm.json").readText()) } catch (_: Exception) { null }
            if (arm?.optString("run") == run) break
            check(SystemClock.elapsedRealtime() < deadline) { "Bounded mount was not armed" }
            Thread.sleep(25)
        }
        val fs = StatFs(volume.path)
        assertEquals(64L * 1024 * 1024, fs.blockSizeLong * fs.blockCountLong)
        assertEquals(64L, fs.totalBytes / (1024 * 1024))
        assertEquals(64L, Os.statvfs(volume.path).f_files)
        val prior = File(volume, "retained.media").apply { writeBytes(ByteArray(4096) { (it % 251).toByte() }) }
        val expected = prior.readBytes()
        val denied = StorageCapacity.directory(File(volume, "denied"))
        assertEquals(volume, StorageCapacity.directory(volume))
        val linked = File(volume, "linked-directory")
        java.nio.file.Files.createSymbolicLink(linked.toPath(), denied.toPath())
        try { StorageCapacity.directory(linked); fail("Linked directory was accepted") }
        catch (_: IllegalArgumentException) { assertTrue(java.nio.file.Files.isSymbolicLink(linked.toPath())) }
        Os.chmod(denied.path, 320) // 0500: this app UID cannot create a child.
        var exhausted = false
        for (index in 0..64) {
            try { Os.close(Os.open(File(volume, "inode-$index").path, OsConstants.O_CREAT or OsConstants.O_EXCL or OsConstants.O_WRONLY, 384)) }
            catch (error: Exception) { assertTrue(StorageCapacity.isFull(error)); exhausted = true; break }
        }
        assertTrue("Controlled inode bound not reached", exhausted)
        assertEquals(0L, Os.statvfs(volume.path).f_ffree)
        assertTrue(StorageCapacity.available(volume) > StorageCapacity.RESERVE)
        fun failure(open: () -> Unit): Exception {
            try { open() } catch (error: Exception) { return error }
            throw AssertionError("Open unexpectedly succeeded")
        }
        fun errno(error: Throwable, code: Int): Boolean = generateSequence(error) { it.cause.takeUnless { c -> c === it } }
            .take(8).any { it is ErrnoException && it.errno == code }
        val stream = failure { FileOutputStream(File(volume, "new-stream.media")).close() }
        val descriptor = failure { ParcelFileDescriptor.open(File(volume, "new-descriptor.media"),
            ParcelFileDescriptor.MODE_CREATE or ParcelFileDescriptor.MODE_WRITE_ONLY).close() }
        val native = failure { Os.close(Os.open(File(volume, "new-native.media").path, OsConstants.O_CREAT or OsConstants.O_WRONLY, 384)) }
        val directory = failure { StorageCapacity.directory(File(volume, "new-directory")) }
        val permissionDirectory = failure { StorageCapacity.directory(File(denied, "new-directory")) }
        val permission = failure { FileOutputStream(File(denied, "denied.media")).close() }
        val missing = failure { Os.close(Os.open(File(volume, "missing.media").path, OsConstants.O_RDONLY, 0)) }
        assertTrue(stream is FileNotFoundException && errno(stream, OsConstants.ENOSPC))
        // Android 36 ParcelFileDescriptor.open discards the ErrnoException
        // cause. Never infer errno by parsing this wrapper's path/message.
        assertTrue(descriptor is FileNotFoundException && descriptor.cause == null)
        assertTrue(native is ErrnoException && errno(native, OsConstants.ENOSPC))
        assertTrue(directory is ErrnoException && errno(directory, OsConstants.ENOSPC))
        assertTrue(permissionDirectory is ErrnoException && errno(permissionDirectory, OsConstants.EACCES))
        assertTrue(permission is FileNotFoundException && errno(permission, OsConstants.EACCES))
        assertTrue(missing is ErrnoException && errno(missing, OsConstants.ENOENT))
        write("observed", JSONObject().put("run", run).put("realEnospcOpens", 2).put("realEaccesOpen", true)
            .put("realEnospcMkdir", true).put("realEaccesMkdir", true).put("realEnoentOpen", true).put("byteCapacityAboveReserve", true).put("platformDescriptorLostCause", true)
            .put("inputStorageClassification", StorageCapacity.fileError(stream, "unavailable"))
            .put("exportStorageClassification", StorageCapacity.fileError(stream, "destinationUnavailable"))
            .put("permissionClassification", StorageCapacity.fileError(permission, "unavailable")))
        for (category in listOf("unavailable", "destinationUnavailable")) {
            assertEquals("insufficientStorage", StorageCapacity.fileError(stream, category))
            assertEquals("insufficientStorage", StorageCapacity.fileError(native, category))
            assertEquals(category, StorageCapacity.fileError(descriptor, category))
            assertEquals("permissionDenied", StorageCapacity.fileError(permission, category))
            assertEquals("permissionDenied", StorageCapacity.fileError(permissionDirectory, category))
            assertEquals("insufficientStorage", StorageCapacity.fileError(directory, category))
            assertEquals(category, StorageCapacity.fileError(missing, category))
            // A filename/error message containing a phrase cannot establish errno.
            assertEquals(category, StorageCapacity.fileError(FileNotFoundException("No space left on device"), category))
        }
        assertArrayEquals(expected, prior.readBytes())
        assertFalse(File(volume, "new-stream.media").exists())
        assertFalse(File(volume, "new-descriptor.media").exists())
        write("passed", JSONObject().put("run", run).put("passed", true).put("priorBytesPreserved", true))
    }
}
