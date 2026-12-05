package com.example.video_converter

import android.content.ClipData
import android.content.Intent
import android.net.Uri
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

/** Parser boundary only; does not claim real URI grant or chooser acceptance. */
@RunWith(AndroidJUnit4::class)
class ViewRoutePolicyTest {
    @Test fun actualViewDataWinsOverUnchosenStreamsAndClipData() {
        val chosen = Uri.parse("content://owned-generated/clip/nonce/fixture.mp4")
        val unchosen = Uri.parse("content://unchosen-denied/never-open")
        val intent = Intent(Intent.ACTION_VIEW).setDataAndType(chosen,"video/mp4")
            .putExtra(Intent.EXTRA_STREAM,unchosen).apply {
                clipData=ClipData.newRawUri("unchosen",unchosen)
            }
        assertEquals(listOf(chosen),InboundIntentPolicy.candidates(intent))
        assertTrue(InboundIntentPolicy.accepts(InboundIntentPolicy.candidates(intent)!!))
    }
    @Test fun unsupportedViewDataCannotBeReplacedByValidClipFallback() {
        val network=Uri.parse("https://example.invalid/not-a-local-input")
        val intent=Intent(Intent.ACTION_VIEW).setDataAndType(network,"video/mp4").apply {
            clipData=ClipData.newRawUri("owned",Uri.parse("content://owned-generated/fixture.mp4"))
        }
        assertEquals(listOf(network),InboundIntentPolicy.candidates(intent))
        assertFalse(InboundIntentPolicy.accepts(InboundIntentPolicy.candidates(intent)!!))
    }
}
