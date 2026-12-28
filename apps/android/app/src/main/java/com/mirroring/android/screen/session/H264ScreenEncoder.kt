package com.mirroring.android.screen.session

import android.content.Context
import android.content.Intent
import android.graphics.Point
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.DisplayMetrics
import android.util.Log
import android.view.Display
import android.view.WindowManager
import com.mirroring.android.media.H264Nal
import java.util.concurrent.Executors

class H264ScreenEncoder(
    private val context: Context,
    private val resultCode: Int,
    private val resultData: Intent,
    private var bitrateBps: Int = 10_000_000,
    private var fps: Int = 60,
    private val onFrame: (List<ByteArray>, Long, Boolean) -> Unit,
    private val onError: (String) -> Unit,
    private val onStopped: () -> Unit,
) {
    private val controlExecutor = Executors.newSingleThreadExecutor { r -> Thread(r, "ScreenEncoder-Control") }
    private val mainHandler = Handler(Looper.getMainLooper())
    @Volatile private var running = false
    @Volatile private var projection: MediaProjection? = null
    @Volatile private var session: CodecSession? = null
    @Volatile private var virtualDisplay: VirtualDisplay? = null
    private var displayManager: DisplayManager? = null
    private var displayListener: DisplayManager.DisplayListener? = null
    private var projectionCallback: MediaProjection.Callback? = null
    @Volatile private var pendingEdge: Int = 0
    @Volatile private var pendingBitrateBps: Int = 0
    @Volatile private var pendingFps: Int = 0

    data class EncoderStats(
        val configuredBitrateBps: Int,
        val producedBytes: Long,
        val framesOut: Int,
        val maxFrameBytes: Int,
        val keyframes: Int,
        val keyframeRequests: Long,
    )

    private class CodecSession(
        val codec: MediaCodec,
        val thread: Thread,
        val width: Int,
        val height: Int,
        initialBitrateBps: Int,
    ) {
        @Volatile var running = true
        @Volatile var sps: ByteArray? = null
        @Volatile var pps: ByteArray? = null
        @Volatile var configuredBitrateBps: Int = initialBitrateBps
        val statsLock = Any()
        var producedBytes: Long = 0
        var framesOut: Int = 0
        var maxFrameBytes: Int = 0
        var keyframes: Int = 0
        var keyframeRequests: Long = 0
    }

    fun currentProjection(): MediaProjection? = projection

    fun currentCaptureSize(maxCap: Int = 2560): Pair<Int, Int> {
        val metrics = DisplayMetrics()
        @Suppress("DEPRECATION")
        (context.getSystemService(Context.WINDOW_SERVICE) as WindowManager)
            .defaultDisplay.getRealMetrics(metrics)
        var width = metrics.widthPixels
        var height = metrics.heightPixels
        if (width <= 0 || height <= 0) {
            val fallback = context.resources.displayMetrics
            width = fallback.widthPixels
            height = fallback.heightPixels
        }
        val maxDim = maxOf(width, height)
        if (maxDim > maxCap) {
            val scale = maxCap.toFloat() / maxDim
            width = (width * scale).toInt()
            height = (height * scale).toInt()
        }
        width = (width / 2 * 2).coerceIn(16, maxCap)
        height = (height / 2 * 2).coerceIn(16, maxCap)
        return width to height
    }

    /// Scale current capture size to maxEdge preserving aspect ratio, rounded to 16.
    fun computeTargetSize(maxEdge: Int): Pair<Int, Int> {
        val cap = maxOf(1920, maxEdge).coerceAtMost(3840)
        val (w, h) = currentCaptureSize(maxCap = cap)
        val maxDim = maxOf(w, h)
        // If requested edge is >= native max dimension, don't downscale.
        if (maxEdge <= 0 || maxEdge >= maxDim) {
            return w to h
        }
        val scale = maxEdge.toFloat() / maxDim.toFloat()
        var nw = (w * scale).toInt()
        var nh = (h * scale).toInt()
        nw = (nw / 16 * 16).coerceIn(16, 3840)
        nh = (nh / 16 * 16).coerceIn(16, 3840)
        return nw to nh
    }

    fun start() {
        if (running) return
        val manager = context.getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
        val newProjection = try {
            manager.getMediaProjection(resultCode, resultData)
        } catch (e: Exception) {
            Log.e(TAG, "getMediaProjection failed", e)
            null
        }
        if (newProjection == null) {
            onError("Screen capture permission could not be used.")
            return
        }
        running = true
        projection = newProjection
        val callback = object : MediaProjection.Callback() {
            override fun onStop() {
                Log.i(TAG, "MediaProjection stopped by system")
                if (running) {
                    running = false
                    controlExecutor.execute { stopInternal() }
                    onStopped()
                }
            }
        }
        projectionCallback = callback
        newProjection.registerCallback(callback, mainHandler)
        controlExecutor.execute {
            try {
                startCodecLocked()
            } catch (e: Exception) {
                Log.e(TAG, "Failed to start H.264 encoder", e)
                onError("The screen encoder could not start.")
            }
        }
        registerDisplayListener()
    }

    /// Live surface swap: stop old codec, create a new codec with updated
    /// dimensions/bitrate, and resize/reattach the existing VirtualDisplay.
    /// MediaProjection stays alive and createVirtualDisplay is never called twice.
    fun resize(targetEdge: Int, bitrateBps: Int, fps: Int = 0) {
        controlExecutor.execute {
            this.pendingEdge = targetEdge
            this.pendingBitrateBps = bitrateBps
            if (fps > 0) this.pendingFps = fps
            if (!running) return@execute
            val current = session
            current?.running = false
            current?.thread?.interrupt()
            stopCodecLocked()
            session = null
            try {
                startCodecLocked()
            } catch (e: Exception) {
                Log.e(TAG, "Live resize failed: ${e.message}")
                onError("The encoder could not resize.")
            }
        }
    }

    private fun startCodecLocked() {
        if (!running) return
        val activeProjection = projection ?: return
        if (session != null) return
        val edge = pendingEdge
        pendingEdge = 0
        val br = if (pendingBitrateBps > 0) pendingBitrateBps else bitrateBps
        pendingBitrateBps = 0
        val requestedFps = if (pendingFps > 0) pendingFps else fps
        pendingFps = 0
        val activeFps = resolveFps(requestedFps)
        fps = activeFps
        if (activeFps != requestedFps) Log.i(TAG, "Requested ${requestedFps}fps capped to ${activeFps}fps by display")
        val (width, height) = if (edge > 0) computeTargetSize(edge) else currentCaptureSize()
        val highRes = maxOf(width, height) > 1920
        val level = when {
            highRes -> MediaCodecInfo.CodecProfileLevel.AVCLevel51
            activeFps > 30 -> MediaCodecInfo.CodecProfileLevel.AVCLevel42
            else -> MediaCodecInfo.CodecProfileLevel.AVCLevel4
        }
        val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, width, height).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
            setInteger(MediaFormat.KEY_BIT_RATE, br)
            setInteger(MediaFormat.KEY_FRAME_RATE, activeFps)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 5)
            setInteger(MediaFormat.KEY_BITRATE_MODE, MediaCodecInfo.EncoderCapabilities.BITRATE_MODE_CBR)
            setInteger(
                MediaFormat.KEY_PROFILE,
                if (highRes) MediaCodecInfo.CodecProfileLevel.AVCProfileHigh else MediaCodecInfo.CodecProfileLevel.AVCProfileBaseline,
            )
            setInteger(MediaFormat.KEY_LEVEL, level)
            setInteger(MediaFormat.KEY_MAX_B_FRAMES, 0) // requested: no B-frames
            setInteger(MediaFormat.KEY_PRIORITY, 0)     // requested
        }
        val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
        try {
            codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        } catch (e: Exception) {
            Log.w(TAG, "Encoder rejected baseline profile/level, retrying defaults: ${e.message}")
            val fallback = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, width, height).apply {
                setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
                setInteger(MediaFormat.KEY_BIT_RATE, br)
                setInteger(MediaFormat.KEY_FRAME_RATE, activeFps)
                setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 5)
                setInteger(MediaFormat.KEY_BITRATE_MODE, MediaCodecInfo.EncoderCapabilities.BITRATE_MODE_CBR)
            }
            codec.configure(fallback, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        }
        val inputSurface = codec.createInputSurface()
        codec.start()
        // Requested low-latency hint. It must be applied after start(), otherwise
        // MediaCodec rejects the parameter and the encoder runs in normal mode.
        try {
            codec.setParameters(Bundle().apply { putInt(MediaCodec.PARAMETER_KEY_LOW_LATENCY, 1) })
        } catch (e: Exception) {
            Log.w(TAG, "Low-latency parameter not accepted: ${e.message}")
        }
        val density = context.resources.displayMetrics.densityDpi
        val existingDisplay = virtualDisplay
        if (existingDisplay != null) {
            existingDisplay.resize(width, height, density)
            existingDisplay.setSurface(inputSurface)
            inputSurface.release()
        } else {
            val created = activeProjection.createVirtualDisplay(
                "MirroringShare",
                width,
                height,
                density,
                DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
                inputSurface,
                null,
                null,
            ) ?: run {
                inputSurface.release()
                try { codec.stop() } catch (_: Exception) {}
                try { codec.release() } catch (_: Exception) {}
                throw IllegalStateException("createVirtualDisplay returned null")
            }
            inputSurface.release()
            virtualDisplay = created
        }
        val newSession = CodecSession(codec, Thread({ encodeLoop(codec, width, height) }, "ScreenEncoder"), width, height, br)
        session = newSession
        newSession.thread.start()
        requestKeyframe()
        Log.i(TAG, "Encoder started ${width}x${height}@${activeFps} bitrate=$br edge=$edge")
    }

    private fun resolveFps(requested: Int): Int {
        val desired = requested.coerceIn(1, 144)
        val rates = try {
            val manager = context.getSystemService(Context.DISPLAY_SERVICE) as DisplayManager
            manager.getDisplay(Display.DEFAULT_DISPLAY)?.supportedModes
                ?.map { kotlin.math.round(it.refreshRate).toInt() }
                ?.filter { it > 0 }
                ?: emptyList()
        } catch (_: Exception) {
            emptyList()
        }
        val maxRate = rates.maxOrNull() ?: return desired
        return desired.coerceAtMost(maxRate)
    }

    private fun encodeLoop(codec: MediaCodec, width: Int, height: Int) {
        val bufferInfo = MediaCodec.BufferInfo()
        val current = session
        var sps: ByteArray? = null
        var pps: ByteArray? = null
        while (running && current?.running == true) {
            try {
                val index = codec.dequeueOutputBuffer(bufferInfo, 1_000)
                when {
                    index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        val updated = codec.outputFormat
                        for (key in listOf("csd-0", "csd-1")) {
                            val bytes = updated.getByteBuffer(key)?.let { buffer ->
                                ByteArray(buffer.remaining()).also { buffer.get(it) }
                            } ?: continue
                            val nals = H264Nal.splitAnnexB(bytes).ifEmpty { listOf(bytes) }
                            for (nal in nals) {
                                when (H264Nal.nalType(nal)) {
                                    7 -> { sps = nal; current?.sps = nal }
                                    8 -> { pps = nal; current?.pps = nal }
                                }
                            }
                        }
                    }
                    index >= 0 -> {
                        val output = codec.getOutputBuffer(index)
                        if (output != null && bufferInfo.size > 0) {
                            val data = ByteArray(bufferInfo.size)
                            output.position(bufferInfo.offset)
                            output.get(data)
                            if (bufferInfo.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0) {
                                val nals = H264Nal.splitAnnexB(data).ifEmpty { listOf(data) }
                                for (nal in nals) {
                                    when (H264Nal.nalType(nal)) {
                                        7 -> { sps = nal; current?.sps = nal }
                                        8 -> { pps = nal; current?.pps = nal }
                                    }
                                }
                            } else {
                                val nals = H264Nal.splitAnnexB(data)
                                for (nal in nals) {
                                    when (H264Nal.nalType(nal)) {
                                        7 -> { sps = nal; current?.sps = nal }
                                        8 -> { pps = nal; current?.pps = nal }
                                    }
                                }
                                val keyframe = bufferInfo.flags and MediaCodec.BUFFER_FLAG_KEY_FRAME != 0
                                val outNals = ArrayList<ByteArray>(nals.size + 2)
                                if (keyframe) {
                                    if (nals.none { H264Nal.nalType(it) == 7 }) (sps ?: current?.sps)?.let { outNals.add(it) }
                                    if (nals.none { H264Nal.nalType(it) == 8 }) (pps ?: current?.pps)?.let { outNals.add(it) }
                                }
                                outNals.addAll(nals)
                                if (outNals.isNotEmpty()) {
                                    val frameBytes = data.size.toLong()
                                    current?.let { active ->
                                        synchronized(active.statsLock) {
                                            active.producedBytes += frameBytes
                                            active.framesOut++
                                            if (data.size > active.maxFrameBytes) active.maxFrameBytes = data.size
                                            if (keyframe) active.keyframes++
                                        }
                                    }
                                    onFrame(outNals, bufferInfo.presentationTimeUs, keyframe)
                                }
                            }
                        }
                        codec.releaseOutputBuffer(index, false)
                    }
                    index == MediaCodec.INFO_TRY_AGAIN_LATER -> {}
                    index == MediaCodec.INFO_OUTPUT_BUFFERS_CHANGED -> {}
                }
            } catch (e: IllegalStateException) {
                Log.d(TAG, "Encoder loop stopped: ${e.message}")
                break
            } catch (e: Exception) {
                if (running) Log.w(TAG, "Encoder loop error: ${e.message}")
            }
        }
    }

    private fun stopCodecLocked() {
        val current = session ?: return
        session = null
        current.running = false
        try { virtualDisplay?.setSurface(null) } catch (_: Exception) {}
        try { current.codec.stop() } catch (_: Exception) {}
        current.thread.interrupt()
        try { current.thread.join(500) } catch (_: InterruptedException) {}
        try { current.codec.release() } catch (_: Exception) {}
    }

    private fun registerDisplayListener() {
        val manager = context.getSystemService(Context.DISPLAY_SERVICE) as DisplayManager
        displayManager = manager
        val listener = object : DisplayManager.DisplayListener {
            override fun onDisplayAdded(displayId: Int) {}
            override fun onDisplayRemoved(displayId: Int) {}
            override fun onDisplayChanged(displayId: Int) {
                if (displayId != Display.DEFAULT_DISPLAY || !running) return
                controlExecutor.execute {
                    if (!running) return@execute
                    val current = session ?: return@execute
                    val (width, height) = currentCaptureSize()
                    if (width == current.width && height == current.height) return@execute
                    Log.i(TAG, "Display rotated -> restarting encoder at ${width}x${height}")
                    stopCodecLocked()
                    session = null
                    try {
                        startCodecLocked()
                    } catch (e: Exception) {
                        Log.e(TAG, "Encoder restart failed after rotation", e)
                        onError("The encoder could not restart after rotation.")
                    }
                }
            }
        }
        manager.registerDisplayListener(listener, mainHandler)
        displayListener = listener
    }

    fun requestKeyframe() {
        val active = session ?: return
        val codec = active.codec
        synchronized(active.statsLock) { active.keyframeRequests++ }
        try {
            val params = Bundle().apply { putInt(MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME, 0) }
            codec.setParameters(params)
        } catch (e: Exception) {
            Log.w(TAG, "Keyframe request failed: ${e.message}")
        }
    }

    /// Update the encoder bitrate at runtime via MediaCodec setParameters.
    /// Never resizes, never sends a new offer — only changes the bitrate knob.
    fun setBitrate(bitrateBps: Int) {
        val active = session ?: return
        try {
            val params = Bundle().apply { putInt(MediaCodec.PARAMETER_KEY_VIDEO_BITRATE, bitrateBps) }
            active.codec.setParameters(params)
            active.configuredBitrateBps = bitrateBps
        } catch (e: Exception) {
            Log.w(TAG, "Set bitrate failed: ${e.message}")
        }
    }

    fun consumeStats(): EncoderStats? {
        val active = session ?: return null
        synchronized(active.statsLock) {
            val stats = EncoderStats(
                configuredBitrateBps = active.configuredBitrateBps,
                producedBytes = active.producedBytes,
                framesOut = active.framesOut,
                maxFrameBytes = active.maxFrameBytes,
                keyframes = active.keyframes,
                keyframeRequests = active.keyframeRequests,
            )
            active.producedBytes = 0
            active.framesOut = 0
            active.maxFrameBytes = 0
            active.keyframes = 0
            active.keyframeRequests = 0
            return stats
        }
    }

    fun stop() {
        if (!running && session == null) return
        running = false
        controlExecutor.execute {
            stopCodecLocked()
            stopInternal()
        }
    }

    private fun stopInternal() {
        stopCodecLocked()
        try { virtualDisplay?.release() } catch (_: Exception) {}
        virtualDisplay = null
        displayListener?.let { listener ->
            try { displayManager?.unregisterDisplayListener(listener) } catch (_: Exception) {}
        }
        displayListener = null
        displayManager = null
        projectionCallback?.let { callback ->
            try { projection?.unregisterCallback(callback) } catch (_: Exception) {}
        }
        projectionCallback = null
        try { projection?.stop() } catch (_: Exception) {}
        projection = null
        controlExecutor.shutdown()
    }

    companion object {
        private const val TAG = "H264ScreenEncoder"

        fun currentDisplaySize(context: Context): Pair<Int, Int> {
            val metrics = DisplayMetrics()
            @Suppress("DEPRECATION")
            (context.getSystemService(Context.WINDOW_SERVICE) as WindowManager)
                .defaultDisplay.getRealMetrics(metrics)
            var width = metrics.widthPixels
            var height = metrics.heightPixels
            if (width <= 0 || height <= 0) {
                val fallback = context.resources.displayMetrics
                width = fallback.widthPixels
                height = fallback.heightPixels
            }
            val maxDim = maxOf(width, height)
            if (maxDim > 2560) {
                val scale = 2560f / maxDim
                width = (width * scale).toInt()
                height = (height * scale).toInt()
            }
            return ((width / 2 * 2).coerceIn(16, 1920)) to ((height / 2 * 2).coerceIn(16, 1920))
        }
    }
}
