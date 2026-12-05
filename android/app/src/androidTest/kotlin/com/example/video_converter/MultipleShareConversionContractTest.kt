package com.example.video_converter

import androidx.test.ext.junit.runners.AndroidJUnit4
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

/** Protocol tests only. Not compiled/executed by source preparation. */
@RunWith(AndroidJUnit4::class)
class MultipleShareConversionContractTest {
    private val c=MultipleShareConversionContract
    private val run="a".repeat(32)
    private val sha="b".repeat(64)
    private val source="3fbec00fec62d0204f0f3bd94b4b97a05ffce415"
    private fun rejected(block:()->Unit) {
        var rejected=false
        try { block() } catch(_:IllegalArgumentException) { rejected=true }
        assertTrue("Typed invalid protocol must fail closed",rejected)
    }
    private fun vector(done:Boolean)=JSONArray().apply {
        for(index in 0..1) {
            val id="179231000000000$index-"+index.toString().repeat(16)
            put(JSONObject().put("index",index).put("inputAttempt","00000000-0000-0000-0000-00000000000$index")
                .put("jobID",id).put("jobRecordSHA256",sha).put("requestSHA256",sha).put("snapshotsSHA256",sha)
                .put("state",if(done) "completed" else "ready").put("runCount",if(done) 1 else 0).put("encodeAttempts",if(done) 1 else 0)
                .put("resultPath",if(done) "results/$id/result-AABBCC/result.mp4" else JSONObject.NULL)
                .put("resultBytes",if(done) 575839 else JSONObject.NULL).put("resultSHA256",if(done) sha else JSONObject.NULL)
                .put("artifactSHA256",if(done) sha else JSONObject.NULL))
        }
    }
    private fun queue(done:Boolean,rows:JSONArray)=JSONObject().put("version",1).put("id","batch-1792310000000000")
        .put("revision",if(done) 11 else 6).put("stopAfterCurrent",false).put("sha256",sha).put("members",JSONArray().apply {
            for(index in 0..1) put(JSONObject().put("jobId",rows.getJSONObject(index).getString("jobID")).put("state",if(done) "completed" else "waiting"))
        })
    private fun ack(stage:String)=JSONObject().put("caseRun",run).put("productSource",source).put("apkSHA256",sha)
        .put("stage",stage).put("markerSHA256",sha).put("actualTwoResultDecodesVerified",c.stages.indexOf(stage)>=5).apply {
            for(flag in c.auditFlags) put(flag,true)
        }
    @Test fun noJobStagesRejectAdmissionAndReadyStageRejectsPrematureEncoding() {
        for(stage in c.stages.take(4)) { c.validateMembers(stage,JSONArray());rejected { c.validateMembers(stage,vector(false)) } }
        c.validateMembers(c.stages[4],vector(false))
        rejected { c.validateMembers(c.stages[4],vector(true)) }
        rejected { c.validateMembers(c.stages[4],vector(false).apply { getJSONObject(0).put("runCount",true) }) }
    }
    @Test fun onlySeparateExplicitStartAuthorizesConversionStages() {
        for((index,stage) in c.stages.withIndex()) c.validateTapBoundary(stage,if(index>=4) 1 else 0,if(index>=5) 1 else 0,if(index>=6) 1 else 0,index==6)
        rejected { c.validateTapBoundary(c.stages[4],1,1,0,false) }
        rejected { c.validateTapBoundary(c.stages[5],2,1,0,false) }
        rejected { c.validateTapBoundary(c.stages[6],1,1,0,true) }
        rejected { c.validateTapBoundary(c.stages[5],1,1,0,true) }
    }
    @Test fun twoDistinctJobsAndPathsMayHaveIdenticalEncodedBytesSHA() {
        val rows=vector(true);c.validateMembers(c.stages[5],rows)
        assertEquals(rows.getJSONObject(0).getString("resultSHA256"),rows.getJSONObject(1).getString("resultSHA256"))
        rejected { c.validateMembers(c.stages[5],vector(true).apply { getJSONObject(1).put("jobID",getJSONObject(0).getString("jobID")) }) }
        rejected { c.validateMembers(c.stages[5],vector(true).apply { getJSONObject(1).put("inputAttempt",getJSONObject(0).getString("inputAttempt")) }) }
        rejected { c.validateMembers(c.stages[5],vector(true).apply { getJSONObject(1).put("resultPath",getJSONObject(0).getString("resultPath")) }) }
    }
    @Test fun resultPathAndMeasuredByteBoundRejectUnownedOrUnmeasuredResults() {
        for((key,value) in listOf("resultPath" to "../other/result.mp4","resultPath" to "results/other/result-AABBCC/result.mp4","resultBytes" to 0,"resultBytes" to 4194305,"resultBytes" to true,"artifactSHA256" to "unknown")) {
            rejected { c.validateMembers(c.stages[5],vector(true).apply { getJSONObject(0).put(key,value) }) }
        }
    }
    @Test fun queueBindsOrderedJobsOneAdmissionAndFiveStartTransitions() {
        val ready=vector(false);c.validateQueue(c.stages[4],queue(false,ready),ready,6L)
        val done=vector(true);c.validateQueue(c.stages[5],queue(true,done),done,6L)
        rejected { c.validateQueue(c.stages[5],queue(true,done).put("revision",10),done,6L) }
        rejected { c.validateQueue(c.stages[4],queue(false,ready).put("stopAfterCurrent",true),ready,6L) }
        rejected { c.validateQueue(c.stages[4],queue(false,ready).apply { getJSONArray("members").getJSONObject(0).put("jobId",ready.getJSONObject(1).getString("jobID")) },ready,6L) }
        rejected { c.validateQueue(c.stages[3],queue(false,ready),JSONArray(),null) }
    }
    @Test fun requestUsesActualWireEncoderAndOmitsIdentityEdits() {
        c.validateRequest(JSONObject(c.request.toString()))
        rejected { c.validateRequest(JSONObject(c.request.toString()).apply { getJSONObject("videoSettings").put("encoder","mediaCodec") }) }
        rejected { c.validateRequest(JSONObject(c.request.toString()).apply { getJSONObject("videoSettings").put("edits",JSONObject().put("schemaVersion",1)) }) }
        rejected { c.validateRequest(JSONObject(c.request.toString()).apply { getJSONObject("videoSettings").put("frameRate",true) }) }
    }
    @Test fun ackCannotClaimDecodeBeforeStartOrOmitDecodeAfterCommit() {
        for(stage in c.stages) c.validateACK(ack(stage),run,source,sha,stage,sha)
        rejected { c.validateACK(ack(c.stages[4]).put("actualTwoResultDecodesVerified",true),run,source,sha,c.stages[4],sha) }
        rejected { c.validateACK(ack(c.stages[5]).put("actualTwoResultDecodesVerified",false),run,source,sha,c.stages[5],sha) }
        rejected { c.validateACK(ack(c.stages[5]).put("actualTwoResultDecodesVerified",1),run,source,sha,c.stages[5],sha) }
    }
    @Test fun allAuditFactsAreTypedTrueAndACKIdentityIsExact() {
        val stage=c.stages[5]
        for(flag in c.auditFlags) for(value in listOf<Any>(false,1,"true")) rejected { c.validateACK(ack(stage).put(flag,value),run,source,sha,stage,sha) }
        rejected { c.validateACK(ack(stage),"c".repeat(32),source,sha,stage,sha) }
        rejected { c.validateACK(ack(stage),run,source,sha,stage,"d".repeat(64)) }
        rejected { c.validateACK(ack(stage).put("unhandledAuthority",true),run,source,sha,stage,sha) }
    }
}
