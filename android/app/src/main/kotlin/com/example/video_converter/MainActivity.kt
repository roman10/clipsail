package com.example.video_converter

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import android.content.Intent
import android.os.Bundle
import android.content.Context
import com.google.android.play.core.review.ReviewManagerFactory
import com.google.android.play.core.review.ReviewInfo
import io.flutter.plugin.common.MethodChannel
import androidx.lifecycle.Lifecycle

class MainActivity : FlutterActivity() {
    override fun provideFlutterEngine(context: Context): FlutterEngine? = if (ProcessingHost.token != null) ProcessingHost.engine else null
    override fun shouldDestroyEngineWithHost() = !ProcessingHost.ownsActive(flutterEngine)
    private var reviewInfo: ReviewInfo? = null
    private var reviewGeneration = 0
    private fun reviewForeground() = !isFinishing && !isDestroyed &&
        lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED) && hasWindowFocus()
    private var commercePlatform: CommercePlatform? = null
    private var mediaPlatform: MediaPlatform? = null
    private var inputPlatform: InputPlatform? = null
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) inputPlatform?.receiveInbound(intent)
        mediaPlatform?.restorePicker(savedInstanceState?.getString("nativeExportPickerAttempt"))
    }
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        inputPlatform?.receiveInbound(intent)
    }
    override fun onSaveInstanceState(outState: Bundle) {
        outState.putString("nativeExportPickerAttempt", mediaPlatform?.pendingPickerId)
        super.onSaveInstanceState(outState)
    }
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        if (!BuildConfig.CLIPSAIL_COMMUNITY_BUILD) {
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "video_converter/reviews")
                .setMethodCallHandler { call, result ->
                    when (call.method) {
                        "prepare" -> {
                            reviewInfo = null
                            val generation = ++reviewGeneration
                            if (!reviewForeground()) { result.success(false) }
                            else {
                                try {
                                    val manager = ReviewManagerFactory.create(this)
                                    manager.requestReviewFlow().addOnCompleteListener { task ->
                                        val valid = generation == reviewGeneration && reviewForeground() && task.isSuccessful
                                        if (valid) reviewInfo = task.result
                                        result.success(valid)
                                    }
                                } catch (_: Exception) { result.success(false) }
                            }
                        }
                        "request" -> {
                            val info = reviewInfo; reviewInfo = null
                            if (info != null && reviewForeground()) {
                                // Completion cannot establish whether a prompt appeared.
                                try { ReviewManagerFactory.create(this).launchReviewFlow(this, info) }
                                catch (_: Exception) { /* Optional store service is unavailable. */ }
                            }
                            result.success(null)
                        }
                        else -> result.notImplemented()
                    }
                }
            commercePlatform = CommercePlatform.attach(this, flutterEngine)
        }
        ProcessingHost.attach(this, flutterEngine)
        mediaPlatform = MediaPlatform(this, flutterEngine.dartExecutor.binaryMessenger)
        inputPlatform = InputPlatform(this, flutterEngine.dartExecutor.binaryMessenger)
    }
    @Deprecated("Uses the platform document picker's activity result")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (mediaPlatform?.onActivityResult(requestCode, resultCode, data) == true) return
        if (inputPlatform?.onActivityResult(requestCode, resultCode, data) == true) return
        super.onActivityResult(requestCode, resultCode, data)
    }
    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        ProcessingNotifications.permissionResult(this, requestCode)
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }
    override fun onDestroy() {
        commercePlatform?.detach(this)
        ProcessingHost.detach(this)
        mediaPlatform?.close()
        inputPlatform?.close()
        super.onDestroy()
    }
    override fun onResume() { super.onResume(); commercePlatform?.resume(this); ProcessingHost.foreground(this, true) }
    override fun onPause() { commercePlatform?.pause(this); super.onPause() }
    override fun onStop() { commercePlatform?.pause(this); reviewInfo = null; ++reviewGeneration; ProcessingHost.foreground(this, false); super.onStop() }
}
