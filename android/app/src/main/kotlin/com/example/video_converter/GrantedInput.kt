package com.example.video_converter

import android.content.ContentResolver
import android.content.res.AssetFileDescriptor
import android.net.Uri
import android.os.Build
import android.os.CancellationSignal
import android.os.ParcelFileDescriptor
import android.provider.MediaStore
import java.io.InputStream

/** Owns only the representation granted by the provider, never its backing path. */
internal class GrantedInput(val stream: InputStream, val bytes: Long?) {
    companion object {
        fun open(resolver: ContentResolver, uri: Uri, signal: CancellationSignal): GrantedInput? {
            // Preserve the API 36 MediaStore representation-selection path.
            if (Build.VERSION.SDK_INT >= 36 && uri.authority == MediaStore.AUTHORITY) {
                val descriptor = MediaStore.openFileDescriptor(resolver, uri, "r", signal) ?: return null
                try {
                    return GrantedInput(ParcelFileDescriptor.AutoCloseInputStream(descriptor),
                        descriptor.statSize.takeIf { it > 0 })
                } catch (error: Exception) {
                    try { descriptor.close() } catch (_: Exception) {}
                    throw error
                }
            }
            val descriptor = resolver.openAssetFileDescriptor(uri, "r", signal) ?: return null
            return asset(descriptor)
        }

        internal fun asset(descriptor: AssetFileDescriptor): GrantedInput {
            try {
                // createInputStream honors both the offset and declared segment
                // length. The raw ParcelFileDescriptor may cover an entire APK.
                val bytes = descriptor.length.takeIf { it > 0 }
                return GrantedInput(descriptor.createInputStream(), bytes)
            } catch (error: Exception) {
                try { descriptor.close() } catch (_: Exception) {}
                throw error
            }
        }
    }
}
