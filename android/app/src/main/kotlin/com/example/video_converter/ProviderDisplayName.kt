package com.example.video_converter

/** Presentation metadata only: preserve at most 128 Unicode code points.
 * Do not split supplementary characters or derive a provider/file path. The
 * existing Dart display-name sanitizer still handles controls and separators.
 */
internal object ProviderDisplayName {
    private const val maximumCodePoints = 128

    fun bounded(value: String?): String? {
        if (value == null) return null
        var end = 0
        var count = 0
        while (end < value.length && count < maximumCodePoints) {
            end += Character.charCount(Character.codePointAt(value, end))
            count++
        }
        return value.substring(0, end)
    }
}
