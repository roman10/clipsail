package com.example.video_converter

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import com.arthenica.ffmpegkit.FFmpegKit
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference

/** One process-owned engine and one user-started lease. No restart/boot work. */
internal object ProcessingHost {
    var engine: FlutterEngine? = null
        private set
    private var activity = WeakReference<Activity>(null)
    private var visible = false
    private var channel: MethodChannel? = null
    private var pending: MethodChannel.Result? = null
    private val handler = Handler(Looper.getMainLooper())
    var token: String? = null
        private set
    var service: ProcessingService? = null
    private var stopped = false
    private var lastStop: String? = null
    private var attachments = 0
    private var detachments = 0
    private var generation = 0

    fun attach(host: Activity, flutter: FlutterEngine) {
        activity = WeakReference(host)
        attachments++
        if (engine === flutter) return
        check(token == null)
        channel?.setMethodCallHandler(null)
        engine = flutter
        generation++
        val app = host.applicationContext
        val debug = app.applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE != 0
        channel = MethodChannel(flutter.dartExecutor.binaryMessenger, "video_converter/processing_lifecycle").also { methods ->
            methods.setMethodCallHandler { call, result ->
                try {
                    if (PerformanceMetrics.handle(app, call, result, visible)) return@setMethodCallHandler
                    if (call.method == "policy") { result.success("foregroundService"); return@setMethodCallHandler }
                    if (call.method == "notificationStatus") { result.success(ProcessingNotifications.status(app)); return@setMethodCallHandler }
                    if (call.method == "requestNotifications") {
                        check(visible && token == null)
                        ProcessingNotifications.request(activity.get() ?: throw IllegalStateException(), result)
                        return@setMethodCallHandler
                    }
                    if (call.method == "notificationSettings") {
                        check(visible && token == null)
                        ProcessingNotifications.settings(activity.get() ?: throw IllegalStateException())
                        result.success(null); return@setMethodCallHandler
                    }
                    if (call.method == "snapshot" && debug) {
                        result.success(mapOf("activeToken" to token, "serviceRunning" to (service != null), "serviceType" to (service?.foregroundServiceType ?: 0), "lastStop" to lastStop,
                            "attachments" to attachments, "detachments" to detachments, "engineGeneration" to generation,
                            "notificationRequestPending" to ProcessingNotifications.hasPending)); return@setMethodCallHandler
                    }
                    if (call.method == "recreateActivity" && debug) {
                        check(token != null)
                        val current = activity.get() ?: throw IllegalStateException()
                        result.success(null); handler.post { current.recreate() }; return@setMethodCallHandler
                    }
                    val id = call.argument<String>("token") ?: throw IllegalArgumentException()
                    require(id.matches(Regex("[A-Za-z0-9-]{8,160}")))
                    when (call.method) {
                        "begin" -> {
                            check(token == null && visible && activity.get()?.isFinishing == false)
                            token = id; pending = result; stopped = false; lastStop = null
                            try {
                                app.startForegroundService(Intent(app, ProcessingService::class.java)
                                    .setAction(ProcessingService.START).putExtra("token", id))
                                handler.postDelayed({ if (token == id && pending != null) failed(id) }, 5000)
                            } catch (_: Exception) { failed(id) }
                        }
                        "progress" -> {
                            if (token == id && !stopped) {
                                val percent = call.argument<Int>("percent")!!
                                val stage = call.argument<String>("stage")!!
                                require(percent in 0..99 && stage in listOf("inspecting", "planning", "processing", "correction", "validating"))
                                service?.update(percent, stage)
                            }
                            result.success(null)
                        }
                        "stopReason" -> result.success(if (token == id) lastStop else null)
                        "finish" -> { finish(id); result.success(null) }
                        else -> result.notImplemented()
                    }
                } catch (_: Exception) { result.error("lifecycleUnavailable", "Processing could not start.", null) }
            }
        }
    }
    fun foreground(host: Activity, value: Boolean) {
        if (activity.get() === host) visible = value
    }
    fun detach(host: Activity) {
        ProcessingNotifications.detach(host)
        detachments++
        if (activity.get() === host) {
            visible = false; activity.clear()
            if (token == null) { channel?.setMethodCallHandler(null); channel = null; engine = null }
        }
    }
    fun ownsActive(candidate: FlutterEngine?) = token != null && candidate != null && engine === candidate
    fun ready(id: String) {
        if (token == id) { pending?.success("foregroundService"); pending = null }
    }
    fun failed(id: String) {
        if (token != id) return
        pending?.error("lifecycleUnavailable", "Processing could not start.", null); pending = null
        finish(id)
    }
    fun stop(id: String, reason: String) {
        if (token != id || stopped) return
        stopped = true; lastStop = reason
        // Native cancellation is also needed when Dart is about to be suspended.
        FFmpegKit.cancel()
        channel?.invokeMethod("stop", mapOf("token" to id, "reason" to reason))
        ready(id)
        service?.release()
    }
    private fun finish(id: String) {
        if (token != id) return
        token = null; pending = null
        val current = service; service = null
        current?.release()
        if (activity.get() == null) {
            val retained = engine
            handler.post {
                if (retained != null && !(engine === retained && activity.get() != null)) {
                    if (engine === retained) { channel?.setMethodCallHandler(null); channel = null; engine = null }
                    retained.destroy()
                }
            }
        }
    }
}
