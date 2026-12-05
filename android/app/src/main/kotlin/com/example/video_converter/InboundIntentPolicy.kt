package com.example.video_converter

import android.content.Intent
import android.net.Uri

/** Parsing never queries or opens a provider, including unchosen attachments. */
internal object InboundIntentPolicy {
    const val maximumItems = 32
    fun candidates(intent: Intent?): List<Uri>? {
        if (intent == null || intent.action !in listOf(Intent.ACTION_SEND, Intent.ACTION_SEND_MULTIPLE, Intent.ACTION_VIEW)) return null
        return try {
            val uris = mutableListOf<Uri>()
            if (intent.action == Intent.ACTION_VIEW) intent.data?.let { uris.add(it) }
            else if (intent.action == Intent.ACTION_SEND_MULTIPLE) {
                @Suppress("DEPRECATION")
                intent.getParcelableArrayListExtra<android.os.Parcelable>(Intent.EXTRA_STREAM)?.let { items ->
                    items.take(maximumItems + 1).forEach { uris.add(it as? Uri ?: Uri.EMPTY) }
                }
            } else {
                @Suppress("DEPRECATION")
                intent.getParcelableExtra<android.os.Parcelable>(Intent.EXTRA_STREAM)?.let { uris.add(it as? Uri ?: Uri.EMPTY) }
            }
            if (uris.isEmpty()) intent.clipData?.let { clip ->
                for (index in 0 until minOf(clip.itemCount, maximumItems + 1)) uris.add(clip.getItemAt(index).uri ?: Uri.EMPTY)
            }
            uris
        } catch (_: RuntimeException) { emptyList() }
    }
    fun accepts(uris: List<Uri>) = uris.isNotEmpty() && uris.size <= maximumItems && uris.all { it.scheme == "content" }
}
