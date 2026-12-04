package com.firoz.tvextend

import android.media.MediaCodec
import android.media.MediaFormat
import android.os.Build
import android.util.Log
import android.view.Surface
import java.nio.ByteBuffer

/**
 * Hardware H.264 decoder that draws straight onto the screen with as little buffering as possible.
 * Frames are rendered the moment they are decoded (no timestamp scheduling), and if several
 * decoded frames are waiting, only the newest is shown.
 */
class VideoDecoder(
    private val surface: Surface,
    private val onNeedKeyframe: () -> Unit,
) {
    private var codec: MediaCodec? = null
    private var outputThread: Thread? = null
    @Volatile private var running = false

    private var width = 0
    private var height = 0
    private var waitingForKeyframe = true

    @Synchronized
    fun setVideoSize(w: Int, h: Int) {
        if (w != width || h != height) {
            releaseCodec()
            width = w
            height = h
        }
        waitingForKeyframe = true
    }

    /** Called from the network thread for every frame. */
    @Synchronized
    fun decode(data: ByteArray, isKeyframe: Boolean, ptsUs: Long) {
        if (width == 0 || height == 0) return

        if (waitingForKeyframe && !isKeyframe) return

        if (codec == null) {
            if (!startCodec(data)) {
                onNeedKeyframe()
                return
            }
        }
        val c = codec ?: return

        try {
            val index = c.dequeueInputBuffer(INPUT_TIMEOUT_US)
            if (index < 0) {
                // Decoder is behind. Drop this frame and resync on the next keyframe.
                waitingForKeyframe = true
                onNeedKeyframe()
                return
            }
            val buffer = c.getInputBuffer(index) ?: return
            buffer.clear()
            if (data.size > buffer.capacity()) {
                c.queueInputBuffer(index, 0, 0, ptsUs, 0)
                waitingForKeyframe = true
                onNeedKeyframe()
                return
            }
            buffer.put(data)
            c.queueInputBuffer(index, 0, data.size, ptsUs, 0)
            if (isKeyframe) waitingForKeyframe = false
        } catch (e: Exception) {
            Log.e(TAG, "decoder error, resetting", e)
            releaseCodec()
            waitingForKeyframe = true
            onNeedKeyframe()
        }
    }

    @Synchronized
    fun reset() {
        releaseCodec()
        waitingForKeyframe = true
    }

    @Synchronized
    fun release() {
        releaseCodec()
        width = 0
        height = 0
    }

    // ---------------------------------------------------------------------

    private fun startCodec(keyframe: ByteArray): Boolean {
        val (sps, pps) = H264.findParameterSets(keyframe)
        if (sps == null || pps == null) {
            Log.w(TAG, "keyframe without SPS/PPS")
            return false
        }

        // Try with low-latency hints first, then plain, in case a vendor decoder rejects a key.
        for (withHints in listOf(true, false)) {
            var c: MediaCodec? = null
            try {
                c = MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
                c.configure(buildFormat(sps, pps, withHints), surface, null, 0)
                c.setVideoScalingMode(MediaCodec.VIDEO_SCALING_MODE_SCALE_TO_FIT)
                c.start()
                codec = c
                startOutputThread(c)
                Log.i(TAG, "decoder ${c.name} started ${width}x$height (lowLatencyHints=$withHints)")
                return true
            } catch (e: Exception) {
                Log.w(TAG, "configure failed (hints=$withHints): ${e.message}")
                runCatching { c?.release() }
            }
        }
        return false
    }

    private fun buildFormat(sps: ByteArray, pps: ByteArray, withHints: Boolean): MediaFormat {
        val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, width, height)
        format.setByteBuffer("csd-0", ByteBuffer.wrap(H264.START_CODE + sps))
        format.setByteBuffer("csd-1", ByteBuffer.wrap(H264.START_CODE + pps))
        format.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, width * height)
        if (withHints) {
            format.setInteger(MediaFormat.KEY_PRIORITY, 0) // realtime
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                format.setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
            }
            // Vendor low-latency switches (same ones Moonlight uses). Ignored by other chips.
            format.setInteger("vdec-lowlatency", 1)                        // Amlogic (Chromecast w/ Google TV, many TVs)
            format.setInteger("vendor.qti-ext-dec-low-latency.enable", 1) // Qualcomm
            format.setInteger("vendor.low-latency.enable", 1)             // some MediaTek / others
        }
        return format
    }

    private fun startOutputThread(c: MediaCodec) {
        running = true
        outputThread = Thread({
            val info = MediaCodec.BufferInfo()
            while (running) {
                try {
                    var index = c.dequeueOutputBuffer(info, OUTPUT_TIMEOUT_US)
                    if (index < 0) continue
                    // If more frames are already decoded, skip to the newest one.
                    while (true) {
                        val next = c.dequeueOutputBuffer(info, 0)
                        if (next < 0) break
                        c.releaseOutputBuffer(index, false)
                        index = next
                    }
                    c.releaseOutputBuffer(index, true)
                } catch (e: IllegalStateException) {
                    break // codec stopped/released
                }
            }
        }, "tvextend-render").apply { start() }
    }

    private fun releaseCodec() {
        running = false
        outputThread?.join(300)
        outputThread = null
        codec?.let { c ->
            runCatching { c.stop() }
            runCatching { c.release() }
        }
        codec = null
    }

    companion object {
        private const val TAG = "VideoDecoder"
        private const val INPUT_TIMEOUT_US = 30_000L
        private const val OUTPUT_TIMEOUT_US = 10_000L
    }
}

/** Minimal Annex-B helpers. */
object H264 {
    val START_CODE = byteArrayOf(0, 0, 0, 1)

    /** Returns (SPS, PPS) without start codes, or nulls if missing. */
    fun findParameterSets(data: ByteArray): Pair<ByteArray?, ByteArray?> {
        var sps: ByteArray? = null
        var pps: ByteArray? = null
        val starts = mutableListOf<Pair<Int, Int>>() // (startCodeIndex, nalIndex)
        var i = 0
        while (i + 3 <= data.size) {
            if (data[i] == 0.toByte() && data[i + 1] == 0.toByte()) {
                if (data[i + 2] == 1.toByte()) {
                    starts.add(i to i + 3); i += 3; continue
                }
                if (i + 4 <= data.size && data[i + 2] == 0.toByte() && data[i + 3] == 1.toByte()) {
                    starts.add(i to i + 4); i += 4; continue
                }
            }
            i++
        }
        for ((n, s) in starts.withIndex()) {
            val nalStart = s.second
            val nalEnd = if (n + 1 < starts.size) starts[n + 1].first else data.size
            if (nalStart >= nalEnd) continue
            when (data[nalStart].toInt() and 0x1F) {
                7 -> if (sps == null) sps = data.copyOfRange(nalStart, nalEnd)
                8 -> if (pps == null) pps = data.copyOfRange(nalStart, nalEnd)
            }
            if (sps != null && pps != null) break
        }
        return sps to pps
    }
}
