package dev.clipsail.nativeui

import android.system.Os
import androidx.test.ext.junit.runners.AndroidJUnit4
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/** Filesystem contracts only. All claims are NEW synthetic fixture operations,
 * never real historical Send/Save/checkout/start. No app or device UI action. */
@RunWith(AndroidJUnit4::class)
class NativeActionLedgerInstrumentationTests {
    private fun fixture(role: String, body: (File, File) -> Unit) {
        val contract = NativeSmokeContract.read()
        require(contract.arguments.getString("rootLedgerFilesystemTests") == "1") {
            "Disabled: explicit Root filesystem-test authority required"
        }
        val parent = contract.freshLedgerDirectory(role)
        body(File(parent, "lineage"), File(parent, "run-one"))
        // Retain this small namespace, including failures; never delete evidence.
    }
    private fun refuses(body: () -> Unit) {
        var refused = false
        try { body() } catch (_: Exception) { refused = true }
        assertTrue("Required fail-closed refusal", refused)
    }
    private fun newLedger(root: File, run: File) = NativeActionLedger.initializeNewLineage(
        root, run, "new-synthetic-fixture", "explicit-test-device-product")
    private fun continuation(root: File, run: File) = NativeActionLedger(
        root, run, "new-synthetic-fixture", "explicit-test-device-product")

    @Test fun missingContinuationNeverInitializesDirectoryOrManifest() = fixture("missing") { root, run ->
        refuses { continuation(root, run) }
        assertFalse(root.exists())
        check(root.mkdir())
        refuses { continuation(root, run) }
        assertFalse(File(root, "lineage.json").exists())
        refuses { newLedger(root, run) }
    }
    @Test fun uncertainClaimBlocksSuccessorRunAndDifferentAction() = fixture("uncertain") { root, run ->
        val first = newLedger(root, run)
        first.claim("synthetic-delivery-one", "send")
        val second = continuation(root, File(run.parentFile, "run-two"))
        refuses { second.claim("synthetic-delivery-one", "send") }
        refuses { second.claim("synthetic-delivery-one", "renamed-action") }
        second.claim("distinct-synthetic-delivery", "send")
        refuses { newLedger(root, run) }
    }
    @Test fun verifiedOutcomeNeverUnlocksClaim() = fixture("complete") { root, run ->
        val ledger = newLedger(root, run)
        val claim = ledger.claim("synthetic-save-one", "save")
        ledger.recordVerifiedOutcome(claim, "synthetic-unit-fixture-proof-not-native-success")
        refuses { ledger.claim("synthetic-save-one", "save") }
    }
    @Test fun lostManifestOrChangedBindingRefusesWithoutRepair() = fixture("lost") { root, run ->
        val ledger = newLedger(root, run)
        ledger.claim("synthetic-checkout", "checkout")
        refuses { NativeActionLedger(root, run, "new-synthetic-fixture", "different-device-product") }
        val before = root.list()!!.toSet()
        check(File(root, "lineage.json").delete()) // This new test fixture's intentional mutation only.
        refuses { continuation(root, run) }
        assertEquals(before - "lineage.json", root.list()!!.toSet())
    }
    @Test fun ephemeralOrSymlinkLineageRefusesInitialization() = fixture("symlink") { root, run ->
        refuses { NativeActionLedger.initializeNewLineage(run, run, "new", "device-product") }
        Os.symlink(run.path, root.path)
        refuses { newLedger(root, run) }
    }
}
