package com.example.video_converter

import android.content.Context
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** Normal builds contain no metrics methods or codec inventory implementation. */
internal object PerformanceMetrics {
    @Suppress("UNUSED_PARAMETER")
    fun handle(app: Context, call: MethodCall, result: MethodChannel.Result, foreground: Boolean): Boolean = false
}
