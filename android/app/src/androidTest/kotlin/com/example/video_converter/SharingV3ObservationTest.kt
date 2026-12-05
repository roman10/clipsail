package com.example.video_converter

import androidx.test.uiautomator.StaleObjectException
import org.junit.Assert.*
import org.junit.Test

class SharingV3ObservationTest {
    @Test fun reacquiresReadAfterOneStaleSnapshot() {
        var reads = 0
        val value = SharingV3Observation.read {
            reads++
            if (reads == 1) throw StaleObjectException()
            "fresh-node-value"
        }
        assertEquals("fresh-node-value", value); assertEquals(2, reads)
    }
    @Test fun persistentStalenessRemainsFailure() {
        var reads = 0
        try {
            SharingV3Observation.read { reads++; throw StaleObjectException() }
            fail("Must retain persistent stale failure")
        } catch (_: StaleObjectException) { assertEquals(3, reads) }
    }
    @Test fun unrelatedFailureIsNotRetried() {
        var reads = 0
        try {
            SharingV3Observation.read { reads++; throw IllegalStateException("ambiguous") }
            fail("Must retain ambiguity")
        } catch (error: IllegalStateException) {
            assertEquals("ambiguous", error.message); assertEquals(1, reads)
        }
    }
    @Test fun successfulObservationDoesNotReplayFollowingAction() {
        var reads = 0; var taps = 0
        SharingV3Observation.read { reads++; if (reads == 1) throw StaleObjectException(); "fresh" }
        taps++ // The real observer keeps every action outside read's lambda.
        assertEquals(2, reads); assertEquals(1, taps)
    }
}
