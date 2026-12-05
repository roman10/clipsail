package com.example.video_converter

import androidx.test.uiautomator.StaleObjectException

/** Read-only blocks must query their nodes again on every invocation.
 * Never wrap a tap, scroll, provider call, durable write or Start in this helper.
 * No broad exceptions are swallowed and no stale node escapes as success.
 */
internal object SharingV3Observation {
    fun <T> read(observe: () -> T): T {
        for (attempt in 0 until 3) {
            try { return observe() }
            catch (stale: StaleObjectException) { if (attempt == 2) throw stale }
        }
        error("Unreachable observation retry")
    }
}
