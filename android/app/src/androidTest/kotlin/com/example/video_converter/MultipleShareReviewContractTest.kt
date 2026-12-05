package com.example.video_converter

import androidx.test.ext.junit.runners.AndroidJUnit4
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

/** Protocol boundary cases, source-only until separately compiled/executed. */
@RunWith(AndroidJUnit4::class)
class MultipleShareReviewContractTest {
    private val source = "3fbec00fec62d0204f0f3bd94b4b97a05ffce415"
    private val run = "a".repeat(32)
    private val sha = "b".repeat(64)
    private fun vector() = JSONArray().apply {
        for (index in 0..1) put(JSONObject().put("index", index)
            .put("attempt", "00000000-0000-0000-0000-00000000000$index")
            .put("displayName", MultipleShareReviewContract.names[index]).put("bytes", MultipleShareReviewContract.fixtureBytes)
            .put("sha256", MultipleShareReviewContract.fixtureSHA)
            .put("receiptSHA256", sha).put("journalSHA256", sha).put("ledgerSHA256", sha))
    }
    private fun ack(stage: String) = JSONObject().put("caseRun", run).put("productSource", source)
        .put("apkSHA256", sha).put("stage", stage).put("markerSHA256", sha).apply {
            for (flag in MultipleShareReviewContract.auditFlags) put(flag, true)
        }
    private fun rejected(block: () -> Unit) {
        var failed = false
        try { block() } catch (_: IllegalArgumentException) { failed = true }
        assertTrue("Invalid protocol observation must fail closed", failed)
    }
    @Test fun noCopyStagesRejectEvenOneCommittedInput() {
        for (stage in MultipleShareReviewContract.stages.take(2)) {
            MultipleShareReviewContract.validateVector(stage, JSONArray())
            rejected { MultipleShareReviewContract.validateVector(stage, vector()) }
        }
    }
    @Test fun reviewRequiresBothOrderedUniqueInputsEvenWhenBytesMatch() {
        val stage = MultipleShareReviewContract.stages[2]
        MultipleShareReviewContract.validateVector(stage, vector())
        val wrongOrder = vector().apply { put(0, vector().getJSONObject(1)); put(1, vector().getJSONObject(0)) }
        rejected { MultipleShareReviewContract.validateVector(stage, wrongOrder) }
        val duplicate = vector().apply { getJSONObject(1).put("attempt", getJSONObject(0).getString("attempt")) }
        rejected { MultipleShareReviewContract.validateVector(stage, duplicate) }
        rejected { MultipleShareReviewContract.validateVector(stage, JSONArray()) }
    }
    @Test fun malformedAttemptUnmeasuredBytesAndBooleanNumberAreRejected() {
        val stage = MultipleShareReviewContract.stages[3]
        for ((key, value) in listOf("attempt" to "------------------------------------", "bytes" to true, "index" to false, "bytes" to 111398L, "sha256" to "c".repeat(64))) {
            val bad = vector().apply { getJSONObject(0).put(key, value) }
            rejected { MultipleShareReviewContract.validateVector(stage, bad) }
        }
    }
    @Test fun extraReceiptFieldsCannotHideUnhandledAuthority() {
        val bad = vector().apply { getJSONObject(0).put("jobID", "not-authorized") }
        rejected { MultipleShareReviewContract.validateVector(MultipleShareReviewContract.stages[4], bad) }
    }
    @Test fun ackRequiresExactStageMarkerAndNonce() {
        val stage = MultipleShareReviewContract.stages[0]
        MultipleShareReviewContract.validateACK(ack(stage), run, source, sha, stage, sha)
        rejected { MultipleShareReviewContract.validateACK(ack(stage), "c".repeat(32), source, sha, stage, sha) }
        rejected { MultipleShareReviewContract.validateACK(ack(stage), run, source, sha, MultipleShareReviewContract.stages[1], sha) }
        rejected { MultipleShareReviewContract.validateACK(ack(stage), run, source, sha, stage, "d".repeat(64)) }
    }
    @Test fun unknownStageCannotAcquireAHostPermit() {
        rejected { MultipleShareReviewContract.validateVector("not-a-stage", JSONArray()) }
        rejected { MultipleShareReviewContract.validateACK(ack("not-a-stage"), run, source, sha, "not-a-stage", sha) }
    }
    @Test fun everyAckAuditFactMustBeTypedTrueAndNoExtraKeys() {
        val stage = MultipleShareReviewContract.stages[2]
        for (flag in MultipleShareReviewContract.auditFlags) {
            for (bad in listOf<Any>(false, 1, "true")) rejected {
                MultipleShareReviewContract.validateACK(ack(stage).put(flag, bad), run, source, sha, stage, sha)
            }
        }
        rejected { MultipleShareReviewContract.validateACK(ack(stage).put("unconsumedPermit", true), run, source, sha, stage, sha) }
    }
}
