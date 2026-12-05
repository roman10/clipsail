package com.example.video_converter

import org.json.JSONArray
import org.json.JSONObject

/** Test-runner-only protocol. No platform/provider calls and no product changes. */
internal object CrossUidConsumerCloseContract {
    val stages = listOf("consumerCloseArrivalBeforeChoice", "consumerCloseSecondCopyActiveBeforeUserCancel", "consumerCloseUserCancellationDrainedFirstRetained")
    val names = listOf("Generated cancellation clip 1.mp4")
    const val fixtureSHA = "a306fc5eae66d96bf2cad6ea85e1be713e154b09c6acb9c2e255da9eb8dc58af"
    const val fixtureBytes = 111399L
    private val uuid = Regex("[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}")
    private fun keys(value: JSONObject) = value.keys().asSequence().toSet()
    private fun integer(value: Any?) = value is Int || value is Long
    fun validateVector(stage: String, rows: JSONArray) {
        require(stage in stages)
        val expectedCount = if (stage == stages[0]) 0 else 1
        require(rows.length() == expectedCount)
        val attempts = mutableSetOf<String>()
        for (index in 0 until rows.length()) {
            val row = rows.getJSONObject(index)
            require(keys(row) == setOf("index", "attempt", "displayName", "bytes", "sha256", "receiptSHA256", "journalSHA256", "ledgerSHA256"))
            require(integer(row.opt("index")) && row.getLong("index") == 0L)
            require(uuid.matches(row.getString("attempt")) && attempts.add(row.getString("attempt")))
            require(row.getString("displayName") == names[index])
            require(integer(row.opt("bytes")) && row.getLong("bytes") == fixtureBytes)
            require(row.getString("sha256") == fixtureSHA)
            for (key in listOf("receiptSHA256", "journalSHA256")) require(Regex("[a-f0-9]{64}").matches(row.getString(key)))
            if (stage == stages[1]) require(row.isNull("ledgerSHA256"))
            else require(Regex("[a-f0-9]{64}").matches(row.getString("ledgerSHA256")))
        }
    }
    val auditFlags = setOf("hostAuditPassed", "priorReceiverProtectedPreserved", "donorPriorFilesPreservedAndOnlyGrantEventsAppended", "grantEventVectorMatchesStage", "oldJobsResultsInputsExportsQueueUnchanged", "exactStageInputAdditionsVerified", "noNewDerivedCaches", "controlledConsumerCloseStageBoundaryVerified")
    fun validateACK(value: JSONObject, run: String, source: String, apk: String, stage: String, markerSHA: String) {
        require(stage in stages)
        require(keys(value) == setOf("caseRun", "productSource", "apkSHA256", "stage", "markerSHA256") + auditFlags)
        for ((key, expected) in mapOf("caseRun" to run, "productSource" to source, "apkSHA256" to apk, "stage" to stage, "markerSHA256" to markerSHA)) require(value.opt(key) is String && value.getString(key) == expected)
        for (flag in auditFlags) require(value.opt(flag) is Boolean && value.getBoolean(flag))
    }
}
