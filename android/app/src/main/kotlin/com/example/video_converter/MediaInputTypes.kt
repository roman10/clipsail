package com.example.video_converter

/** Provider MIME types are discovery hints; the private copy is probed by FFmpeg. */
internal object MediaInputTypes {
    val mimeTypes = arrayOf(
        "audio/*", "video/*", "application/ogg", "application/x-ogg",
        "application/x-matroska", "application/x-flac", "application/flac",
        "application/octet-stream"
    )
}
