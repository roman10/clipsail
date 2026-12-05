package com.example.video_converter

import android.os.SystemClock
import android.util.Log
import org.json.JSONObject

/** Debug AND explicit Dart startup opt-in. No files, IDs or raw errors. */
internal class StartupTiming private constructor() {
    private val queuedNs = now()
    private var startedNs: Long? = null
    private var items = 0L
    private var bytes = 0L

    companion object {
        fun recovery(debugBuild: Boolean, optedIn: Boolean): StartupTiming? = try {
            if (debugBuild && optedIn) StartupTiming() else null
        } catch (_: Exception) { null }
    }

    private fun now(): Long? = try {
        SystemClock.elapsedRealtimeNanos()
    } catch (_: Exception) { null }

    private fun record(event: String, from: Long?) {
        try {
            val now = now()
            Log.d("ClipSailStartup", JSONObject()
                .put("version", 1).put("clock", "android-monotonic-ns")
                .put("stage", "nativeInputRecovery").put("event", event)
                .put("atNs", now ?: JSONObject.NULL).put("elapsedNs",
                    if (from != null && now != null) now - from else JSONObject.NULL)
                .put("verifiedItems", items).put("verifiedBytes", bytes).toString())
        } catch (_: Exception) { /* Never replace recovery or its original error. */ }
    }
    fun queued() = record("queued", queuedNs)
    fun started() {
        startedNs = now()
        record("started", queuedNs)
    }
    fun verified(size: Long) { items++; bytes += size }
    fun finished() = record("end", startedNs)
    fun failed() = record("error", startedNs)
}
