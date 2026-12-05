package com.example.video_converter

import org.json.JSONArray
import org.json.JSONObject

/** Test-runner-only protocol. No platform/provider calls and no product changes. */
internal object MultipleShareConversionContract {
    val stages = listOf("multipleArrivalBeforeChoice", "multipleChoiceBeforeImport", "multiplePrivateCopiesReady", "multipleBatchReviewReady", "multipleAdmittedBeforeQueueStart", "multipleCommittedResultReady", "multipleDoneReturnedLibrary")
    val names = listOf("Generated shared clip 1.mp4", "Generated shared clip 2.mp4")
    const val fixtureSHA = "a306fc5eae66d96bf2cad6ea85e1be713e154b09c6acb9c2e255da9eb8dc58af"
    const val fixtureBytes = 111399L
    private val uuid = Regex("[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}")
    private fun keys(value: JSONObject) = value.keys().asSequence().toSet()
    private fun integer(value: Any?) = value is Int || value is Long
    fun validateVector(stage: String, rows: JSONArray) {
        require(stage in stages)
        val expectedCount = if (stage in stages.take(2)) 0 else 2
        require(rows.length() == expectedCount)
        val attempts = mutableSetOf<String>()
        for (index in 0 until rows.length()) {
            val row = rows.getJSONObject(index)
            require(keys(row) == setOf("index", "attempt", "displayName", "bytes", "sha256", "receiptSHA256", "journalSHA256", "ledgerSHA256"))
            require(integer(row.opt("index")) && row.getLong("index") == index.toLong())
            require(uuid.matches(row.getString("attempt")) && attempts.add(row.getString("attempt")))
            require(row.getString("displayName") == names[index])
            require(integer(row.opt("bytes")) && row.getLong("bytes") == fixtureBytes)
            require(row.getString("sha256") == fixtureSHA)
            for (key in listOf("receiptSHA256", "journalSHA256", "ledgerSHA256")) require(Regex("[a-f0-9]{64}").matches(row.getString(key)))
        }
    }
    val auditFlags = setOf("hostAuditPassed", "priorReceiverProtectedPreserved", "donorPriorFilesPreservedAndOnlyGrantEventsAppended", "grantEventVectorMatchesStage", "typedInputReceiptVectorVerified", "oldJobsResultsInputsExportsPreserved", "boundQueueAndOptionalPolicyChangesVerified", "explicitQueueStartBoundaryVerified", "noDerivedCacheEvicted")
    fun canonical(value: Any?): String = when (value) {
        null, JSONObject.NULL -> "null"
        is JSONObject -> value.keys().asSequence().toList().sorted().joinToString(",", "{", "}") { JSONObject.quote(it) + ":" + canonical(value.get(it)) }
        is JSONArray -> (0 until value.length()).joinToString(",", "[", "]") { canonical(value.get(it)) }
        is String -> JSONObject.quote(value)
        is Boolean, is Int, is Long -> value.toString()
        is Double -> { require(value.isFinite()); JSONObject.numberToString(value) }
        else -> error("Unexpected wire primitive")
    }
    val request = JSONObject().put("operation", "video").put("audioTarget", JSONObject.NULL).put("videoSettings", JSONObject()
        .put("maxLongEdge",1920).put("maxShortEdge",1080).put("frameRate",30).put("videoBitrate",2000000).put("audioBitrate",128000)
        .put("targetBytes",JSONObject.NULL).put("encoder","h264_mediacodec").put("softwareEncoder",false).put("androidCodecName",JSONObject.NULL))
    fun validateRequest(value: JSONObject) {
        val settings=value.getJSONObject("videoSettings")
        for(key in listOf("maxLongEdge","maxShortEdge","frameRate","videoBitrate","audioBitrate")) require(settings.opt(key) is Int)
        require(settings.opt("softwareEncoder") is Boolean)
        require(canonical(value) == canonical(request))
    }
    fun validateMembers(stage: String, rows: JSONArray) {
        val at=stages.indexOf(stage); require(at>=0)
        require(rows.length() == if (at<4) 0 else 2)
        val ids=mutableSetOf<String>();val inputs=mutableSetOf<String>();val paths=mutableSetOf<String>()
        for(index in 0 until rows.length()) {
            val row=rows.getJSONObject(index)
            require(keys(row)==setOf("index","inputAttempt","jobID","jobRecordSHA256","requestSHA256","snapshotsSHA256","state","runCount","encodeAttempts","resultPath","resultBytes","resultSHA256","artifactSHA256"))
            require(integer(row.opt("index")) && row.getInt("index")==index)
            val id=row.getString("jobID");require(Regex("[0-9]{16}-[a-f0-9]{16}").matches(id) && ids.add(id))
            require(uuid.matches(row.getString("inputAttempt")) && inputs.add(row.getString("inputAttempt")))
            for(key in listOf("jobRecordSHA256","requestSHA256","snapshotsSHA256")) require(Regex("[a-f0-9]{64}").matches(row.getString(key)))
            val done=at>=5;require(row.getString("state")==(if(done) "completed" else "ready"))
            require(integer(row.opt("runCount")) && row.getInt("runCount")==(if(done) 1 else 0))
            require(integer(row.opt("encodeAttempts")) && row.getInt("encodeAttempts")==(if(done) 1 else 0))
            if(!done) for(key in listOf("resultPath","resultBytes","resultSHA256","artifactSHA256")) require(row.has(key) && row.isNull(key))
            else {
                val path=row.getString("resultPath");require(Regex("results/"+id+"/result-[A-Za-z0-9]+/result\\.mp4").matches(path) && paths.add(path))
                require(integer(row.opt("resultBytes")) && row.getLong("resultBytes") in 1L..4194304L)
                for(key in listOf("resultSHA256","artifactSHA256")) require(Regex("[a-f0-9]{64}").matches(row.getString(key)))
            }
        }
    }
    fun validateQueue(stage:String, value:Any, rows:JSONArray, admissionRevision:Long?) {
        val at=stages.indexOf(stage);require(at>=0)
        if(at<4) { require(value==JSONObject.NULL && admissionRevision==null);return }
        require(value is JSONObject && admissionRevision!=null)
        require(keys(value)==setOf("version","id","revision","stopAfterCurrent","members","sha256"))
        require(integer(value.opt("version")) && value.getInt("version")==1)
        require(Regex("batch-[0-9]{16}").matches(value.getString("id")))
        require(integer(value.opt("revision")) && value.getLong("revision")==admissionRevision+(if(at>=5) 5 else 0))
        require(value.opt("stopAfterCurrent") is Boolean && !value.getBoolean("stopAfterCurrent"))
        require(Regex("[a-f0-9]{64}").matches(value.getString("sha256")))
        val members=value.getJSONArray("members");require(members.length()==2)
        for(index in 0..1) {
            val member=members.getJSONObject(index);require(keys(member)==setOf("jobId","state"))
            require(member.getString("jobId")==rows.getJSONObject(index).getString("jobID"))
            require(member.getString("state")==(if(at>=5) "completed" else "waiting"))
        }
    }
    fun validateTapBoundary(stage:String,add:Int,start:Int,done:Int,library:Boolean) {
        val at=stages.indexOf(stage);require(at>=0)
        require(add==(if(at>=4) 1 else 0) && start==(if(at>=5) 1 else 0) && done==(if(at>=6) 1 else 0))
        require(library==(at==6))
    }
    fun validateACK(value: JSONObject, run: String, source: String, apk: String, stage: String, markerSHA: String) {
        require(stage in stages)
        require(keys(value) == setOf("caseRun", "productSource", "apkSHA256", "stage", "markerSHA256","actualTwoResultDecodesVerified") + auditFlags)
        for ((key, expected) in mapOf("caseRun" to run, "productSource" to source, "apkSHA256" to apk, "stage" to stage, "markerSHA256" to markerSHA)) require(value.opt(key) is String && value.getString(key) == expected)
        for (flag in auditFlags) require(value.opt(flag) is Boolean && value.getBoolean(flag))
        require(value.opt("actualTwoResultDecodesVerified") is Boolean && value.getBoolean("actualTwoResultDecodesVerified")== (stages.indexOf(stage)>=5))
    }
}
