package dev.clipsail.nativeui

import android.graphics.Rect
import android.os.SystemClock
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.UiObject2
import java.io.File
import java.io.FileOutputStream
import java.security.MessageDigest
import org.json.JSONObject

/** Ordinary accessibility only: no private app hooks or injected job state. */
class NativeUi(private val device: UiDevice, private val productPackage: String,
               private val evidenceDirectory: File) {
    private fun unique(id: String): UiObject2? =
        device.findObjects(By.pkg(productPackage).res(id)).singleOrNull()

    // enabled=false observes disabled controls; null accepts either state.
    // Root also bounds the test process: an OS accessibility query may block
    // beyond the polling deadline. No hidden timeout/idle reconfiguration.
    fun wait(id: String, route: String, actionable: Boolean = false,
             timeoutMs: Long = 20_000, enabled: Boolean? = true): UiObject2 {
        require(timeoutMs in 1..60_000 && (!actionable || enabled == true))
        val end = SystemClock.elapsedRealtime() + timeoutMs
        var previous: Rect? = null
        var stableSince = SystemClock.elapsedRealtime()
        while (SystemClock.elapsedRealtime() < end) {
            try {
                val owner = unique(route)
                val item = unique(id)
                val frame = item?.visibleBounds
                if (device.currentPackageName == productPackage &&
                    owner?.isEnabled == true && contained(owner.visibleBounds) && item != null &&
                    (enabled == null || item.isEnabled == enabled) && frame != null && contained(frame) &&
                    (!actionable || item.isClickable)) {
                    if (frame == previous) {
                        if (SystemClock.elapsedRealtime() - stableSince >= 320) return item
                    } else { previous = Rect(frame); stableSince = SystemClock.elapsedRealtime() }
                } else { previous = null; stableSince = SystemClock.elapsedRealtime() }
            } catch (_: androidx.test.uiautomator.StaleObjectException) {
                previous = null; stableSince = SystemClock.elapsedRealtime()
            } catch (failure: RuntimeException) { capture("query-failed"); throw failure }
            SystemClock.sleep(50)
        }
        capture("missing-stable")
        error("Stable unique identifier/positive route not observed: $id / $route")
    }
    private fun contained(frame: Rect): Boolean = !frame.isEmpty &&
        Rect(0, 0, device.displayWidth, device.displayHeight).contains(frame)

    /** Stable episode identifies the operation, NEVER the observer run UUID. */
    fun clickOnce(id: String, route: String, episode: String,
                  ledger: NativeActionLedger): NativeActionLedger.Claim {
        val before = wait(id, route, actionable = true).visibleBounds
        val item = unique(id)
        val owner = unique(route)
        check(device.currentPackageName == productPackage && owner?.isEnabled == true &&
              contained(owner.visibleBounds) && item?.isEnabled == true &&
              item.isClickable && item.visibleBounds == before && contained(before)) {
            capture("changed-before-action"); "Action owner changed: $id"
        }
        try {
            val claim = ledger.claim(episode, id) // Durable, including on click failure.
            // Ledger fsync can outlive the observed route. A refusal keeps the
            // claim consumed, including when no click has been issued.
            val finalOwner = unique(route)
            val finalItem = unique(id)
            check(device.currentPackageName == productPackage && finalOwner?.isEnabled == true &&
                  contained(finalOwner.visibleBounds) && finalItem?.isEnabled == true &&
                  finalItem.isClickable && finalItem.visibleBounds == before && contained(before)) {
                "Action owner changed after durable claim: $id"
            }
            finalItem!!.click()
            return claim
        } catch (failure: Exception) { runCatching { capture("action-refused") }; throw failure }
    }
    fun capture(name: String) {
        require(evidenceDirectory.isDirectory)
        // Never overwrite a previous failure observation.
        val stem = "$name-${SystemClock.elapsedRealtimeNanos()}"
        device.dumpWindowHierarchy(File(evidenceDirectory, "$stem.xml"))
        check(device.takeScreenshot(File(evidenceDirectory, "$stem.png")))
    }
}

/** Root must preserve this SAME directory across successor observers, outside
 * ephemeral run scratch. A missing ledger is not permission to start a new one.
 * Bind lineage/device/product in Root's reviewed specification; never adopt an
 * historical Send/Save/checkout/start by inventing a success receipt. */
class NativeActionLedger(directory: File, ephemeralRunDirectory: File,
                         lineage: String, deviceProductBinding: String) {
    private val root = checkedRoot(directory, ephemeralRunDirectory, lineage, deviceProductBinding)
    private val binding = "$lineage\n$deviceProductBinding"
    init {
        // Continuation only: a lost manifest/directory never initializes a new
        // ledger, even when the caller supplies the same lineage strings.
        require(root.isDirectory)
        val manifest = File(root, "lineage.json")
        require(manifest.isFile && manifest.canonicalFile == manifest.absoluteFile)
        require(manifest.readBytes().contentEquals(manifestBytes(lineage, deviceProductBinding)))
    }
    companion object {
        /** Explicit first use only. Atomic mkdir refuses any existing leaf.
         * Partial initialization remains retained and blocks a later retry. */
        fun initializeNewLineage(directory: File, ephemeralRunDirectory: File,
                                 lineage: String, deviceProductBinding: String): NativeActionLedger {
            val root = checkedRoot(directory, ephemeralRunDirectory, lineage, deviceProductBinding)
            android.system.Os.mkdir(root.path, 0x1C0) // 0700, absent leaf only.
            syncDirectory(root.parentFile!!)
            exclusive(root, File(root, "lineage.json"), manifestBytes(lineage, deviceProductBinding))
            return NativeActionLedger(root, ephemeralRunDirectory, lineage, deviceProductBinding)
        }
        private fun checkedRoot(directory: File, ephemeral: File, lineage: String, deviceProductBinding: String): File {
            val root = directory.canonicalFile
            val run = ephemeral.canonicalFile
            require(directory.isAbsolute && ephemeral.isAbsolute && directory.absoluteFile == root)
            require(lineage.isNotBlank() && deviceProductBinding.isNotBlank())
            require(!lineage.contains('\n') && !deviceProductBinding.contains('\n'))
            require(root != run && !root.path.startsWith(run.path + File.separator))
            return root
        }
        private fun manifestBytes(lineage: String, deviceProductBinding: String): ByteArray =
            JSONObject().put("lineage", lineage).put("deviceProductBinding", deviceProductBinding).toString().toByteArray(Charsets.UTF_8)

        private fun syncDirectory(directory: File) {
            val fd = android.system.Os.open(directory.path, android.system.OsConstants.O_RDONLY, 0)
            try { android.system.Os.fsync(fd) } finally { android.system.Os.close(fd) }
        }
        private fun exclusive(root: File, file: File, bytes: ByteArray) {
            check(file.createNewFile()) { "Already claimed (complete/uncertain), or ledger IO failure" }
            FileOutputStream(file).use { it.write(bytes); it.fd.sync() }
            syncDirectory(root)
            // A partial write intentionally retains the exclusive claim.
        }
    }
    class Claim internal constructor(internal val file: File)
    fun claim(episode: String, action: String): Claim {
        require(episode.isNotBlank() && action.isNotBlank() && !episode.contains('\n') && !action.contains('\n'))
        val key = MessageDigest.getInstance("SHA-256").digest("$binding\n$episode".toByteArray(Charsets.UTF_8))
            .joinToString("") { "%02x".format(it.toInt() and 255) }
        val file = File(root, "$key.claim")
        exclusive(root, file, JSONObject().put("episode", episode).put("action", action)
            .put("state", "claimed-outcome-unverified").toString().toByteArray(Charsets.UTF_8))
        return Claim(file)
    }
    fun recordVerifiedOutcome(claim: Claim, proofReference: String) {
        require(proofReference.isNotBlank() && claim.file.canonicalFile.parentFile == root)
        FileOutputStream(claim.file, true).use {
            it.write(("\n" + JSONObject().put("verifiedOutcomeProof", proofReference)).toByteArray(Charsets.UTF_8)); it.fd.sync()
        } // Complete claims also remain permanently blocked.
    }

}
