package com.example.video_converter

import android.content.Context
import android.media.MediaCodecList
import android.os.PowerManager
import android.os.Process
import android.os.SystemClock
import android.util.Log
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

/** Explicit Gradle opt-in only. Own-process observations, no OS-setting changes. */
internal object PerformanceMetrics {
    fun handle(app: Context, call: MethodCall, result: MethodChannel.Result, foreground: Boolean): Boolean {
        when (call.method) {
            "performanceReady", "performanceDone" -> {
                // Controlled case IDs only, never paths, codec/native output or
                // media metadata. Entire implementation is absent normally.
                val id = call.argument<String>("case") ?: throw IllegalArgumentException()
                require(id.matches(Regex("[a-z0-9-]{8,80}")))
                Log.i("VCPerformanceLab", "${call.method}:$id")
                result.success(null)
                return true
            }
            "performanceCodecs" -> {
                result.success(MediaCodecList(MediaCodecList.ALL_CODECS).codecInfos
                    .filter { it.isEncoder && it.supportedTypes.any { type -> type.equals("video/avc", ignoreCase = true) } }
                    .sortedBy { it.name }.map { codec -> mapOf(
                        "name" to codec.name, "canonicalName" to codec.canonicalName,
                        "hardwareAccelerated" to codec.isHardwareAccelerated,
                        "softwareOnly" to codec.isSoftwareOnly, "vendor" to codec.isVendor,
                        "alias" to codec.isAlias
                    ) })
                return true
            }
            "performanceMetrics" -> {
                // /proc/self/status exposes only this process. Kernel kB are KiB.
                // RSS/HWM are not Android PSS or iOS physical footprint.
                val status = File("/proc/self/status").readLines()
                fun bytes(field: String): Long {
                    val match = status.asSequence().mapNotNull {
                        Regex("^${field}:\\s+(\\d+)\\s+kB$").matchEntire(it)
                    }.single()
                    return match.groupValues[1].toLong() * 1024L
                }
                val power = app.getSystemService(PowerManager::class.java)
                result.success(mapOf(
                    "uptimeSeconds" to SystemClock.elapsedRealtimeNanos() / 1e9,
                    "cpuSeconds" to Process.getElapsedCpuTime() / 1000.0,
                    "residentBytes" to bytes("VmRSS"),
                    "processLifetimePeakResidentBytes" to bytes("VmHWM"),
                    "thermalState" to power.currentThermalStatus,
                    "lowPowerMode" to power.isPowerSaveMode,
                    "foreground" to foreground
                ))
                return true
            }
            else -> return false
        }
    }
}
