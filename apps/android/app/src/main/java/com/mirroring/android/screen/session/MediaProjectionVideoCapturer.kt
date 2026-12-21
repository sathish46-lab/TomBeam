package com.mirroring.android.screen.session

import android.graphics.ImageFormat
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.Image
import android.media.ImageReader
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Handler
import android.os.HandlerThread
import android.view.Surface
import org.webrtc.CapturerObserver
import org.webrtc.JavaI420Buffer
import org.webrtc.VideoFrame

/**
 * Captures the device screen via MediaProjection and feeds I420 frames into a
 * WebRTC [VideoSource]. Uses an ImageReader as the virtual display target so
 * frames arrive as YUV_420_888 images, which are converted to I420Buffer.
 */
class MediaProjectionVideoCapturer(
    private val mediaProjectionManager: MediaProjectionManager,
    private val width: Int,
    private val height: Int,
    private val frameRate: Int
) {
    private val handlerThread = HandlerThread("MediaProjectionCapturer").apply { start() }
    private val handler = Handler(handlerThread.looper)

    private var mediaProjection: MediaProjection? = null
    private var imageReader: ImageReader? = null
    private var virtualDisplay: VirtualDisplay? = null
    private var observer: CapturerObserver? = null

    fun start(
        resultCode: Int,
        resultData: android.content.Intent,
        observer: CapturerObserver,
        isScreencast: Boolean
    ): Boolean {
        this.observer = observer

        mediaProjection = mediaProjectionManager.getMediaProjection(resultCode, resultData) ?: return false

        imageReader = ImageReader.newInstance(width, height, ImageFormat.YUV_420_888, 2)
        imageReader?.setOnImageAvailableListener({ reader ->
            val image = reader.acquireNextImage() ?: return@setOnImageAvailableListener
            val buffer = toI420Buffer(image)
            if (buffer != null) {
                val frame = VideoFrame(buffer, 0, System.nanoTime())
                observer.onFrameCaptured(frame)
                frame.release()
                buffer.release()
            }
            image.close()
        }, handler)

        val flags = DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR
        virtualDisplay = mediaProjection!!.createVirtualDisplay(
            "MirroringCapture",
            width,
            height,
            1,
            flags,
            imageReader!!.surface,
            null,
            handler
        )

        observer.onCapturerStarted(true)
        return true
    }

    fun stop() {
        virtualDisplay?.release()
        virtualDisplay = null
        imageReader?.close()
        imageReader = null
        mediaProjection?.stop()
        mediaProjection = null
        observer?.onCapturerStopped()
        observer = null
        handlerThread.quitSafely()
    }

    private fun toI420Buffer(image: Image): VideoFrame.I420Buffer? {
        val planes = image.planes
        if (planes.size < 3) return null

        val yPlane = planes[0]
        val uPlane = planes[1]
        val vPlane = planes[2]

        val yRowStride = yPlane.rowStride
        val yPixelStride = yPlane.pixelStride
        val uRowStride = uPlane.rowStride
        val uPixelStride = uPlane.pixelStride
        val vRowStride = vPlane.rowStride
        val vPixelStride = vPlane.pixelStride

        val yBuffer = yPlane.buffer
        val uBuffer = uPlane.buffer
        val vBuffer = vPlane.buffer

        val ySize = yBuffer.remaining()
        val uSize = uBuffer.remaining()
        val vSize = vBuffer.remaining()

        val i420 = JavaI420Buffer.allocate(width, height)

        copyPlane(yBuffer, i420.dataY, ySize, width, yRowStride, yPixelStride)
        val chromaWidth = width / 2
        val chromaHeight = height / 2
        copyPlane(uBuffer, i420.dataU, uSize, chromaWidth, uRowStride, uPixelStride)
        copyPlane(vBuffer, i420.dataV, vSize, chromaWidth, vRowStride, vPixelStride)

        return i420
    }

    private fun copyPlane(
        src: java.nio.ByteBuffer,
        dst: java.nio.ByteBuffer,
        size: Int,
        width: Int,
        rowStride: Int,
        pixelStride: Int
    ) {
        if (pixelStride == 1 && rowStride == width) {
            src.rewind()
            val data = ByteArray(size)
            src.get(data, 0, size)
            dst.put(data)
        } else {
            val rowBytes = width * pixelStride
            src.rewind()
            var row = 0
            while (row * rowStride < src.limit() && row * width < dst.limit()) {
                val start = row * rowStride
                src.position(start)
                val data = ByteArray(rowBytes)
                src.get(data, 0, rowBytes)
                dst.position(row * width)
                dst.put(data, 0, rowBytes)
                row++
            }
        }
    }
}
