package com.example.video_converter

import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.MediaMuxer
import android.os.SystemClock
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/** Synthetic reference through Android directly, independently of FFmpeg. */
@RunWith(AndroidJUnit4::class)
class CodecPixelControlTest {
    @Test fun encodeSyntheticPulsesDirectly() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val useImage = InstrumentationRegistry.getArguments().getString("codecImage") == "true"
        val target = File(context.cacheDir, "codec-pixel-control.mp4")
        check(!target.exists() || target.delete()) // This exact synthetic test-owned file only.
        val format = MediaFormat.createVideoFormat("video/avc", 320, 240).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, if (useImage) MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420Flexible else MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420SemiPlanar)
            setInteger(MediaFormat.KEY_BIT_RATE, 64000)
            setInteger(MediaFormat.KEY_FRAME_RATE, 30)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
        }
        val codec = MediaCodec.createEncoderByType("video/avc")
        val muxer = MediaMuxer(target.path, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        var started = false
        var track = -1
        try {
            codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            codec.start()
            val info = MediaCodec.BufferInfo()
            val frame = ByteArray(320 * 240 * 3 / 2) { 128.toByte() }
            var sent = 0
            var done = false
            val deadline = SystemClock.elapsedRealtime() + 30_000
            while (!done) {
                check(SystemClock.elapsedRealtime() < deadline) { "Direct codec stopped making progress" }
                if (sent <= 90) {
                    val index = codec.dequeueInputBuffer(10_000)
                    if (index >= 0) {
                        if (sent == 90) {
                            codec.queueInputBuffer(index, 0, 0, 3_000_000, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                        } else {
                            frame.fill((if (sent % 30 < 2) 235 else 16).toByte(), 0, 320*240)
                            if (useImage) {
                                val image = codec.getInputImage(index)!!
                                for ((planeIndex, plane) in image.planes.withIndex()) {
                                    val width = if (planeIndex == 0) 320 else 160
                                    val height = if (planeIndex == 0) 240 else 120
                                    val value = if (planeIndex == 0) frame[0] else 128.toByte()
                                    val buffer = plane.buffer
                                    val start = buffer.position()
                                    for (row in 0 until height) for (column in 0 until width) {
                                        buffer.put(start + row * plane.rowStride + column * plane.pixelStride, value)
                                    }
                                }
                            } else codec.getInputBuffer(index)!!.apply { clear(); put(frame) }
                            codec.queueInputBuffer(index, 0, frame.size, sent * 1_000_000L / 30, 0)
                        }
                        sent++
                    }
                }
                val index = codec.dequeueOutputBuffer(info, 10_000)
                if (index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    check(!started)
                    track = muxer.addTrack(codec.outputFormat); muxer.start(); started = true
                } else if (index >= 0) {
                    if (info.size > 0 && info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0) {
                        check(started)
                        codec.getOutputBuffer(index)!!.apply {
                            position(info.offset); limit(info.offset + info.size)
                            muxer.writeSampleData(track, this, info)
                        }
                    }
                    done = info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                    codec.releaseOutputBuffer(index, false)
                }
            }
        } finally {
            try { codec.stop() } finally { codec.release() }
            try { if (started) muxer.stop() } finally { muxer.release() }
        }
        check(target.length() > 0)
    }
}
