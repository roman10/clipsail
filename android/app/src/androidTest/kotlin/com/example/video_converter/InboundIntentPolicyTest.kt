package com.example.video_converter

import android.content.ClipData
import android.content.Intent
import android.net.Uri
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class InboundIntentPolicyTest {
    @Test fun handlesOnlyExplicitMediaActions() {
        assertNull(InboundIntentPolicy.candidates(Intent(Intent.ACTION_MAIN)))
        assertNull(InboundIntentPolicy.candidates(Intent(Intent.ACTION_EDIT)))
        val uri = Uri.parse("content://synthetic/one")
        assertEquals(listOf(uri), InboundIntentPolicy.candidates(Intent(Intent.ACTION_VIEW, uri)))
        assertEquals(listOf(uri), InboundIntentPolicy.candidates(Intent(Intent.ACTION_SEND).putExtra(Intent.EXTRA_STREAM, uri)))
    }
    @Test fun rejectsMissingNetworkFileAndOversizedListsWithoutProviderAccess() {
        assertFalse(InboundIntentPolicy.accepts(emptyList()))
        assertFalse(InboundIntentPolicy.accepts(listOf(Uri.parse("file:///private/media"))))
        assertFalse(InboundIntentPolicy.accepts(listOf(Uri.parse("https://example.invalid/media"))))
        val uris = ArrayList((0..32).map { Uri.parse("content://synthetic/$it") })
        val intent = Intent(Intent.ACTION_SEND_MULTIPLE).putParcelableArrayListExtra(Intent.EXTRA_STREAM, uris)
        val parsed = InboundIntentPolicy.candidates(intent)!!
        assertEquals(33, parsed.size)
        assertFalse(InboundIntentPolicy.accepts(parsed))
        assertTrue(InboundIntentPolicy.accepts(parsed.take(32)))
    }
    @Test fun preservesEveryMultiChoiceAndSupportsClipDataFallback() {
        val one = Uri.parse("content://synthetic/one")
        val two = Uri.parse("content://synthetic/two")
        val intent = Intent(Intent.ACTION_SEND_MULTIPLE).apply {
            clipData = ClipData.newRawUri("synthetic", one).apply { addItem(ClipData.Item(two)) }
        }
        assertEquals(listOf(one, two), InboundIntentPolicy.candidates(intent))
        val duplicate = Intent(Intent.ACTION_SEND_MULTIPLE).putParcelableArrayListExtra(Intent.EXTRA_STREAM, arrayListOf(one, one))
        assertEquals(listOf(one, one), InboundIntentPolicy.candidates(duplicate))
        val malformed = Intent(Intent.ACTION_SEND).putExtra(Intent.EXTRA_STREAM, Intent())
        assertFalse(InboundIntentPolicy.accepts(InboundIntentPolicy.candidates(malformed)!!))
        val mixed = Intent(Intent.ACTION_SEND_MULTIPLE).apply {
            clipData = ClipData.newRawUri("synthetic", one).apply { addItem(ClipData.Item("unsupported")) }
        }
        val parsed = InboundIntentPolicy.candidates(mixed)!!
        assertEquals(2, parsed.size)
        assertFalse(InboundIntentPolicy.accepts(parsed))
    }
}
