package com.mirroring.android.screen.session

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioPlaybackCaptureConfiguration
import android.media.AudioRecord
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.projection.MediaProjection
import android.os.SystemClock
import android.util.Log
import androidx.core.content.ContextCompat

class AacAudioCapture(
    private val context: Context,
    private val projection: MediaProjection,
    private val sampleRate: Int = 48000,
    private val channels: Int = 1,
    private val bitrateBps: Int = 128_000,
    private val onConfig: (ByteArray) -> Unit,
    private val onFrame: (ByteArray, Long) -> Unit,
    private val onError: (String) -> Unit,
) {
    private val lock = Any()

    @Volatile private var running = false
    private var audioRecord: AudioRecord? = null
    private var encoder: MediaCodec? = null
    private var thread: Thread? = null
    private var lastSentConfig: ByteArray? = null

    fun start() {
        synchronized(lock) {
            if (running) return
            if (ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) !=
                PackageManager.PERMISSION_GRANTED
            ) {
                Log.w(TAG, "RECORD_AUDIO not granted; audio capture disabled")
                return
            }
        }

        var record: AudioRecord? = null
        var codec: MediaCodec? = null
        try {
            val playbackConfig = AudioPlaybackCaptureConfiguration.Builder(projection)
                .addMatchingUsage(AudioAttributes.USAGE_MEDIA)
                .addMatchingUsage(AudioAttributes.USAGE_GAME)
                .addMatchingUsage(AudioAttributes.USAGE_UNKNOWN)
                .build()
            val channelMask = if (channels == 2) {
                AudioFormat.CHANNEL_IN_STEREO
            } else {
                AudioFormat.CHANNEL_IN_MONO
            }
            val audioFormat = AudioFormat.Builder()
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .setSampleRate(sampleRate)
                .setChannelMask(channelMask)
                .build()
            val frameBytes = SAMPLES_PER_FRAME * channels * 2
            val minBuffer = AudioRecord.getMinBufferSize(
                sampleRate,
                channelMask,
                AudioFormat.ENCODING_PCM_16BIT,
            )
            if (minBuffer <= 0) {
                throw IllegalStateException("Invalid AudioRecord buffer size $minBuffer")
            }
            record = AudioRecord.Builder()
                .setAudioFormat(audioFormat)
                .setBufferSizeInBytes(maxOf(minBuffer, frameBytes * 2))
                .setAudioPlaybackCaptureConfig(playbackConfig)
                .build()
            if (record.state != AudioRecord.STATE_INITIALIZED) {
                throw IllegalStateException("AudioRecord could not be initialized")
            }

            val format = MediaFormat.createAudioFormat(
                MediaFormat.MIMETYPE_AUDIO_AAC,
                sampleRate,
                channels,
            ).apply {
                setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC)
                setInteger(MediaFormat.KEY_BIT_RATE, bitrateBps)
                setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, frameBytes * 4)
            }
            codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC)
            codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            record.startRecording()
            if (record.recordingState != AudioRecord.RECORDSTATE_RECORDING) {
                throw IllegalStateException("AudioRecord did not start recording")
            }
            codec.start()

            val activeRecord = record
            val activeCodec = codec
            val captureThread = Thread(
                { captureLoop(activeRecord, activeCodec) },
                "AudioCapture",
            )
            synchronized(lock) {
                audioRecord = activeRecord
                encoder = activeCodec
                running = true
                thread = captureThread
            }
            captureThread.start()
            Log.i(TAG, "Audio capture started AAC-LC ${sampleRate}Hz ${channels}ch ${bitrateBps}bps")
        } catch (e: Exception) {
            Log.e(TAG, "Audio capture failed to start: ${e.javaClass.simpleName}: ${e.message}")
            try { if (codec != null) { try { codec.stop() } catch (_: Exception) {} ; codec.release() } } catch (_: Exception) {}
            try { record?.let { try { it.stop() } catch (_: Exception) {} ; it.release() } } catch (_: Exception) {}
            synchronized(lock) {
                audioRecord = null
                encoder = null
                running = false
                thread = null
            }
            Log.w(TAG, "Audio disabled; continuing with video only")
        }
    }

    private fun captureLoop(record: AudioRecord, codec: MediaCodec) {
        val frameBytes = SAMPLES_PER_FRAME * channels * 2
        val pcm = ByteArray(frameBytes)
        val bufferInfo = MediaCodec.BufferInfo()
        var totalFrames = 0L
        val startUs = SystemClock.elapsedRealtimeNanos() / 1000
        var lastNonSilentMs = SystemClock.elapsedRealtime()
        var silenceReported = false
        Log.d(TAG, "Audio capture loop entered thread=${Thread.currentThread().name}")

        try {
            while (running) {
                drainEncoder(codec, bufferInfo)
                var offset = 0
                while (offset < frameBytes && running) {
                    val read = record.read(pcm, offset, frameBytes - offset, AudioRecord.READ_BLOCKING)
                    if (read < 0) {
                        throw IllegalStateException("AudioRecord read failed: $read")
                    }
                    if (read == 0) continue
                    offset += read
                }
                if (!running) break

                val nowMs = SystemClock.elapsedRealtime()
                if (isSilent(pcm)) {
                    if (!silenceReported && nowMs - lastNonSilentMs >= SILENCE_DETECT_MS) {
                        silenceReported = true
                        Log.i(TAG, "Captured PCM silent for ${SILENCE_DETECT_MS}ms (source may be blocked or not playing)")
                    }
                } else {
                    lastNonSilentMs = nowMs
                    silenceReported = false
                }

                val ptsUs = startUs + totalFrames * 1_000_000L / sampleRate
                if (!queuePcm(codec, pcm, ptsUs)) {
                    Log.w(TAG, "Dropped PCM chunk; encoder input unavailable")
                } else {
                    totalFrames += SAMPLES_PER_FRAME
                }
                drainEncoder(codec, bufferInfo)
            }
        } catch (e: Exception) {
            if (running) {
                Log.w(TAG, "Audio capture loop stopped: ${e.javaClass.simpleName}: ${e.message}")
                try { onError(e.javaClass.simpleName) } catch (_: Exception) {}
            }
        } finally {
            synchronized(lock) {
                running = false
                if (audioRecord === record) audioRecord = null
                if (encoder === codec) encoder = null
                if (thread === Thread.currentThread()) thread = null
            }
            try { record.stop() } catch (_: Exception) {}
            try { record.release() } catch (_: Exception) {}
            try { codec.stop() } catch (_: Exception) {}
            try { codec.release() } catch (_: Exception) {}
            Log.i(TAG, "Audio capture stopped")
        }
    }

    private fun queuePcm(codec: MediaCodec, pcm: ByteArray, ptsUs: Long): Boolean {
        repeat(20) {
            if (!running) return false
            val inputIndex = codec.dequeueInputBuffer(5_000)
            if (inputIndex >= 0) {
                val buffer = codec.getInputBuffer(inputIndex)
                if (buffer == null) {
                    codec.queueInputBuffer(inputIndex, 0, 0, ptsUs, 0)
                    return false
                }
                buffer.clear()
                if (buffer.remaining() < pcm.size) {
                    codec.queueInputBuffer(inputIndex, 0, 0, ptsUs, 0)
                    return false
                }
                buffer.put(pcm)
                codec.queueInputBuffer(inputIndex, 0, pcm.size, ptsUs, 0)
                return true
            }
        }
        return false
    }

    private fun drainEncoder(codec: MediaCodec, bufferInfo: MediaCodec.BufferInfo) {
        while (running) {
            val outputIndex = codec.dequeueOutputBuffer(bufferInfo, 0)
            when {
                outputIndex == MediaCodec.INFO_TRY_AGAIN_LATER -> return
                outputIndex == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                    val csd0 = codec.outputFormat.getByteBuffer("csd-0")?.let { buffer ->
                        ByteArray(buffer.remaining()).also { buffer.get(it) }
                    }
                    if (csd0 != null && csd0.isNotEmpty()) emitConfig(csd0)
                }
                outputIndex == MediaCodec.INFO_OUTPUT_BUFFERS_CHANGED -> Unit
                outputIndex >= 0 -> {
                    try {
                        val output = codec.getOutputBuffer(outputIndex)
                        if (output != null && bufferInfo.size > 0) {
                            val bytes = ByteArray(bufferInfo.size)
                            output.position(bufferInfo.offset)
                            output.get(bytes)
                            if (bufferInfo.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0) {
                                if (bytes.isNotEmpty()) emitConfig(bytes)
                            } else if (bytes.isNotEmpty()) {
                                try {
                                    onFrame(bytes, bufferInfo.presentationTimeUs)
                                } catch (e: Exception) {
                                    Log.w(TAG, "Audio frame callback failed: ${e.javaClass.simpleName}")
                                }
                            }
                        }
                    } finally {
                        codec.releaseOutputBuffer(outputIndex, false)
                    }
                }
            }
        }
    }

    private fun emitConfig(bytes: ByteArray) {
        if (lastSentConfig?.contentEquals(bytes) == true) return
        lastSentConfig = bytes.copyOf()
        try {
            onConfig(bytes)
        } catch (e: Exception) {
            Log.w(TAG, "Audio config callback failed: ${e.javaClass.simpleName}")
        }
    }

    private fun isSilent(pcm: ByteArray): Boolean {
        var i = 0
        while (i + 1 < pcm.size) {
            if (pcm[i].toInt() != 0 || pcm[i + 1].toInt() != 0) return false
            i += 2
        }
        return true
    }

    fun stop() {
        val currentRecord: AudioRecord?
        val currentThread: Thread?
        synchronized(lock) {
            if (!running && thread == null) return
            running = false
            currentRecord = audioRecord
            currentThread = thread
        }
        try { currentRecord?.stop() } catch (_: Exception) {}
        try { currentThread?.interrupt() } catch (_: Exception) {}
        if (currentThread != null && currentThread !== Thread.currentThread()) {
            try { currentThread.join(1_500) } catch (_: InterruptedException) {}
        }
        synchronized(lock) {
            thread = null
        }
    }

    companion object {
        private const val TAG = "AacAudioCapture"
        private const val SAMPLES_PER_FRAME = 1024
        private const val SILENCE_DETECT_MS = 3000L
    }
}
