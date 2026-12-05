package dev.clipsail.nativeui

import android.content.Context
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.UiDevice
import java.io.File
import java.io.FileOutputStream
import java.security.MessageDigest
import org.json.JSONObject
import org.json.JSONArray
import org.junit.Test
import org.junit.runner.RunWith

/** Root enables explicitly after prechecking the installed artifact, transport,
 * source and starting route. Never derives an adb transport ID inside the app.
 * No default package/route/control or historical action outcome is supplied. */
internal class NativeSmokeContract private constructor(
    val context: Context, val arguments: Bundle, val caseRun: String,
    val productPackage: String, val apkSHA256: String,
    val rootSourceProofSHA256: String, val rootDeviceProofSHA256: String,
) {
    companion object {
        fun read(): NativeSmokeContract {
            val args = InstrumentationRegistry.getArguments()
            require(args.getString("rootPassiveSmoke") == "1") {
                "Disabled: explicit Root passive-smoke authority required"
            }
            fun required(name: String): String = requireNotNull(args.getString(name)).also {
                require(it.isNotBlank()) { "Nonempty explicit $name" }
            }
            fun digest(name: String): String = required(name).also {
                require(Regex("[0-9a-f]{64}").matches(it)) { "Exact $name SHA256" }
            }
            val caseRun = required("caseRun").also { require(Regex("[0-9a-f]{32}").matches(it)) }
            val context = InstrumentationRegistry.getInstrumentation().targetContext
            val product = required("expectedPackage")
            require(context.packageName == product) { "Actual instrumentation target package" }
            require(Build.FINGERPRINT == required("expectedFingerprint")) { "Actual device build identity" }
            val androidId = Settings.Secure.getString(context.contentResolver, Settings.Secure.ANDROID_ID)
            require(androidId != null && androidId == required("expectedAppAndroidId")) {
                "Actual target-app scoped identity (not shell settings SSAID)"
            }
            val expectedAPK = digest("expectedApkSHA256")
            val apk = File(context.applicationInfo.sourceDir)
            val md = MessageDigest.getInstance("SHA-256")
            apk.inputStream().use { stream ->
                val bytes = ByteArray(65536)
                while (true) { val count = stream.read(bytes); if (count < 0) break; md.update(bytes, 0, count) }
            }
            val actualAPK = md.digest().joinToString("") { "%02x".format(it.toInt() and 255) }
            require(actualAPK == expectedAPK) { "Whole installed base APK matches Root artifact" }
            return NativeSmokeContract(context, args, caseRun, product, actualAPK,
                digest("rootSourceProofSHA256"), digest("rootDeviceProofSHA256"))
        }
    }
    fun required(name: String): String = requireNotNull(arguments.getString(name)).also {
        require(it.isNotBlank()) { "Explicit $name required" }
    }
    fun boolean(name: String): Boolean = when (required(name)) {
        "true" -> true; "false" -> false; else -> error("Exact true/false $name")
    }
    fun optionalBoolean(name: String): Boolean? = when (arguments.getString(name)) {
        null -> null; "true" -> true; "false" -> false; else -> error("Absent or exact true/false $name")
    }
    fun freshLedgerDirectory(role: String): File {
        // Unit fixtures need ordinary filesystem symlink/fsync behavior, not
        // emulated external-storage semantics. This NEW cache subtree is test
        // scratch only; real consequential-operation ledgers must be persistent.
        // Resolve only the trusted Context-owned base before constructing any
        // fixture/lineage leaf. Record Java's actual path resolution in this
        // test terminal; do not infer alias direction from a shell readlink.
        // The ledger still rejects a caller's noncanonical or symlink leaf.
        val rawCacheBase = context.cacheDir
        val cacheBase = rawCacheBase.canonicalFile
        val rawPath = rawCacheBase.absolutePath
        val canonicalPath = cacheBase.path
        require(rawPath.length <= 4096 && canonicalPath.length <= 4096)
        println("NATIVE_LEDGER_TEST_CACHE_BASE raw=$rawPath canonical=$canonicalPath")
        require(cacheBase.isDirectory)
        val parent = File(cacheBase, "native-ui-ledger-validation")
        require(parent.isDirectory || parent.mkdir())
        val directory = File(parent, "$caseRun-$role")
        check(directory.mkdir()) { "Exclusive new ledger unit fixture; prior output retained" }
        return directory
    }
    fun freshDirectory(role: String): File {
        // targetContext is the actual verified UID. Test-context external files
        // may be null/cross-UID. Never write into inputs/jobs/results/journals.
        val parent = File(requireNotNull(context.getExternalFilesDir(null)), "native-ui-validation")
        require(parent.isDirectory || parent.mkdir())
        val directory = File(parent, "$caseRun-$role")
        check(directory.mkdir()) { "Exclusive new observation namespace; prior failures retained" }
        return directory
    }
}

@RunWith(AndroidJUnit4::class)
class NativeUiSmokeTests {
    @Test fun observeExplicitCurrentIdentifierWithoutActions() {
        val contract = NativeSmokeContract.read() // Disabled before UI/files unless Root binds it.
        val route = contract.required("expectedRouteId")
        val control = contract.required("expectedControlId")
        val expectedEnabled = contract.boolean("expectedEnabled")
        val expectedSelected = contract.optionalBoolean("expectedSelected")
        val expectedChecked = contract.optionalBoolean("expectedChecked")
        val directory = contract.freshDirectory("passive")
        val device = UiDevice.getInstance(InstrumentationRegistry.getInstrumentation())
        val ui = NativeUi(device, contract.productPackage, directory)
        var captured = false
        try {
            val node = ui.wait(control, route, actionable = false, timeoutMs = 10_000,
                enabled = expectedEnabled)
            require(expectedSelected == null || node.isSelected == expectedSelected) { "Exact selected state" }
            require(expectedChecked == null || node.isChecked == expectedChecked) { "Exact checked state" }
            val bounds = node.visibleBounds
            ui.capture("passive-current-state")
            captured = true
            val report = JSONObject().put("passiveSmokePassed", true)
                .put("caseRun", contract.caseRun).put("package", contract.productPackage)
                .put("installedBaseAPK_SHA256", contract.apkSHA256)
                .put("rootSourceProofSHA256", contract.rootSourceProofSHA256)
                .put("rootDeviceProofSHA256", contract.rootDeviceProofSHA256)
                .put("routeId", route).put("controlId", control)
                .put("className", node.className).put("text", node.text ?: JSONObject.NULL)
                .put("description", node.contentDescription ?: JSONObject.NULL)
                .put("enabled", node.isEnabled).put("clickable", node.isClickable)
                .put("selected", node.isSelected).put("checked", node.isChecked)
                .put("bounds", JSONArray(listOf(bounds.left, bounds.top, bounds.right, bounds.bottom)))
                .put("issuedAppActions", 0).put("nativeLeaseDirectlyObserved", false)
            val receipt = File(directory, "passive-smoke.json")
            check(receipt.createNewFile())
            FileOutputStream(receipt).use { it.write(report.toString().toByteArray(Charsets.UTF_8)); it.fd.sync() }
        } finally { if (!captured) ui.capture("passive-current-state-failure") }
    }
}
