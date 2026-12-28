import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox
import os

private func h264DecoderOutputCallback(
    decompressionOutputRefCon: UnsafeMutableRawPointer?,
    sourceFrameRefCon: UnsafeMutableRawPointer?,
    status: OSStatus,
    infoFlags: VTDecodeInfoFlags,
    imageBuffer: CVImageBuffer?,
    presentationTimeStamp: CMTime,
    duration: CMTime
) {
    guard let refCon = decompressionOutputRefCon else { return }
    let decoder = Unmanaged<H264VideoDecoder>.fromOpaque(refCon).takeUnretainedValue()
    decoder.handleDecoded(status: status, imageBuffer: imageBuffer, presentationTime: presentationTimeStamp)
}

/// Hardware H.264 decoder using VideoToolbox. Rebuilds the decompression session
/// whenever new SPS/PPS parameter sets arrive, without dropping the TCP connection.
final class H264VideoDecoder {
    private static let log = OSLog(subsystem: "com.mirroring.macos", category: "H264Decoder")

    private let queue = DispatchQueue(label: "com.mirroring.macos.decoder")
    private let queueKey = DispatchSpecificKey<Void>()
    private var session: VTDecompressionSession?
    private var formatDescription: CMVideoFormatDescription?
    private var sps: [UInt8]?
    private var pps: [UInt8]?
    private var stopped = false
    private var lastKeyframeRequestMs: Int64 = 0
    private var lastDecodeErrorMs: Int64 = 0
    private var lastDisplayedSize: CGSize = .zero
    private var sessionNeedsRebuild = false

    struct Metrics {
        let decodeErrors: Int
        let skipToKeyframe: Int
        let lastSkipReason: String
    }

    private let metricsLock = NSLock()
    private var decodeErrorCount = 0
    private var skipToKeyframeCount = 0
    private var lastSkipReason = "none"

    var onDecodedFrame: ((CMSampleBuffer, CGSize) -> Void)?
    var onVideoSizeChanged: ((CGSize) -> Void)?   // new: MTKView resizes aspect ratio
    var onDecodeError: (() -> Void)?

    init() {
        queue.setSpecific(key: queueKey, value: ())
    }

    func decode(_ frame: VideoFrame) {
        queue.async { [weak self] in self?.decodeOnQueue(frame) }
    }

    /// Force a session rebuild from the latest parameter sets (called on new SPS/PPS
    /// after a client-side resize/quality change).
    func reset(sps: [UInt8], pps: [UInt8]) {
        queue.async { [weak self] in
            self?.sps = sps
            self?.pps = pps
            self?.formatDescription = nil
            self?.session = nil
            _ = self?.rebuildSession(sps: sps, pps: pps)
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.stopped = true
            self.teardownSession()
            self.onDecodedFrame = nil
            self.onVideoSizeChanged = nil
            self.onDecodeError = nil
        }
    }

    private func decodeOnQueue(_ frame: VideoFrame) {
        guard !stopped else { return }
        for nal in frame.nals {
            switch H264Nal.type(nal) {
            case 7:
                if sps != nal { sessionNeedsRebuild = true }
                sps = nal
            case 8:
                if pps != nal { sessionNeedsRebuild = true }
                pps = nal
            default: break
            }
        }
        if frame.keyframe || formatDescription == nil {
            guard let sps, let pps else {
                skipFrameAndRequestKeyframe(reason: "missing_sps_pps")
                return
            }
            if formatDescription == nil || sessionNeedsRebuild || !hasCurrentParameterSets(sps: sps, pps: pps) {
                if !rebuildSession(sps: sps, pps: pps) {
                    skipFrameAndRequestKeyframe(reason: "rebuild_failed")
                    return
                }
                sessionNeedsRebuild = false
            }
        } else if sessionNeedsRebuild {
            // Parameter sets changed (e.g. live resize/rotation); wait for the next IDR
            // instead of feeding new-resolution P-frames into the old decoder session.
            skipFrameAndRequestKeyframe(reason: "param_change")
            return
        }
        guard let session, let formatDescription else {
            skipFrameAndRequestKeyframe(reason: "no_session")
            return
        }
        let decodeNals = frame.nals.filter { nal in
            let type = H264Nal.type(nal)
            return type != 7 && type != 8
        }
        guard !decodeNals.isEmpty else { return }
        let avcc = H264Nal.toAVCC(decodeNals)
        guard let sampleBuffer = makeInputSampleBuffer(
            avcc: avcc,
            formatDescription: formatDescription,
            frame: frame
        ) else {
            skipFrameAndRequestKeyframe(reason: "sample_buffer_failed")
            return
        }
        // Asynchronous decompression keeps this queue from blocking on the
        // VideoToolbox decoder. Output order is preserved because temporal
        // processing is not enabled.
        let status = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sampleBuffer,
            flags: [._EnableAsynchronousDecompression],
            frameRefcon: nil,
            infoFlagsOut: nil
        )
        if status != noErr {
            recordDecodeError()
            os_log("H264Decoder: decode error %{public}d", log: Self.log, type: .error, status)
            if status == kVTVideoDecoderMalfunctionErr || status == kVTVideoDecoderBadDataErr {
                teardownSession()
            }
            requestKeyframe()
        }
    }

    private func hasCurrentParameterSets(sps: [UInt8], pps: [UInt8]) -> Bool {
        guard let format = formatDescription else { return false }
        var count = 0
        if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            format, parameterSetIndex: 0, parameterSetPointerOut: nil,
            parameterSetSizeOut: nil, parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil
        ) != noErr || count < 2 {
            return false
        }
        var spsPointer: UnsafePointer<UInt8>?
        var spsSize = 0
        var ppsPointer: UnsafePointer<UInt8>?
        var ppsSize = 0
        guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            format, parameterSetIndex: 0, parameterSetPointerOut: &spsPointer,
            parameterSetSizeOut: &spsSize, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil
        ) == noErr,
        CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            format, parameterSetIndex: 1, parameterSetPointerOut: &ppsPointer,
            parameterSetSizeOut: &ppsSize, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil
        ) == noErr else {
            return false
        }
        guard let spsPointer, let ppsPointer else { return false }
        return Array(UnsafeBufferPointer(start: spsPointer, count: spsSize)) == sps &&
            Array(UnsafeBufferPointer(start: ppsPointer, count: ppsSize)) == pps
    }

    private func rebuildSession(sps: [UInt8], pps: [UInt8]) -> Bool {
        teardownSession()
        var newDescription: CMVideoFormatDescription?
        let status = sps.withUnsafeBufferPointer { spsBuffer -> OSStatus in
            pps.withUnsafeBufferPointer { ppsBuffer -> OSStatus in
                let pointers: [UnsafePointer<UInt8>] = [spsBuffer.baseAddress!, ppsBuffer.baseAddress!]
                let sizes = [sps.count, pps.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: 2,
                    parameterSetPointers: pointers,
                    parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4,
                    formatDescriptionOut: &newDescription
                )
            }
        }
        guard status == noErr, let newDescription else {
            os_log("H264Decoder: format description failed %{public}d", log: Self.log, type: .error, status)
            return false
        }
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
        var callbackRecord = VTDecompressionOutputCallbackRecord()
        callbackRecord.decompressionOutputCallback = h264DecoderOutputCallback
        callbackRecord.decompressionOutputRefCon = Unmanaged.passUnretained(self).toOpaque()
        let decoderSpecification: [String: Any] = [
            kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder as String: true,
        ]
        var newSession: VTDecompressionSession?
        let createStatus = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: newDescription,
            decoderSpecification: decoderSpecification as CFDictionary,
            imageBufferAttributes: attributes as CFDictionary,
            outputCallback: &callbackRecord,
            decompressionSessionOut: &newSession
        )
        guard createStatus == noErr, let newSession else {
            os_log("H264Decoder: session create failed %{public}d", log: Self.log, type: .error, createStatus)
            return false
        }
        let realTimeStatus = VTSessionSetProperty(
            newSession,
            key: kVTDecompressionPropertyKey_RealTime,
            value: kCFBooleanTrue
        )
        if realTimeStatus != noErr {
            os_log("H264Decoder: real-time property not accepted %{public}d", log: Self.log, type: .info, realTimeStatus)
        }
        formatDescription = newDescription
        session = newSession
        let dims = CMVideoFormatDescriptionGetDimensions(newDescription)
        let size = CGSize(width: CGFloat(dims.width), height: CGFloat(dims.height))
        os_log("H264Decoder: VideoToolbox session ready %{public}dx%{public}d",
               log: Self.log, type: .info, dims.width, dims.height)
        // Report size change on the main thread so the Metal view can refit.
        if size != lastDisplayedSize {
            lastDisplayedSize = size
            DispatchQueue.main.async { [weak self] in
                self?.onVideoSizeChanged?(size)
            }
        }
        return true
    }

    private func teardownSession() {
        if let session {
            VTDecompressionSessionInvalidate(session)
        }
        session = nil
        formatDescription = nil
    }

    private func makeInputSampleBuffer(
        avcc: [UInt8],
        formatDescription: CMVideoFormatDescription,
        frame: VideoFrame
    ) -> CMSampleBuffer? {
        var blockBuffer: CMBlockBuffer?
        let blockStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: avcc.count,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: avcc.count,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard blockStatus == kCMBlockBufferNoErr, let blockBuffer else { return nil }
        let replaceStatus = avcc.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return kCMBlockBufferBadCustomBlockSourceErr }
            return CMBlockBufferReplaceDataBytes(
                with: base,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 0,
                dataLength: avcc.count
            )
        }
        guard replaceStatus == kCMBlockBufferNoErr else { return nil }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 90_000),
            presentationTimeStamp: CMTime(value: CMTimeValue(frame.timestamp), timescale: 90_000),
            decodeTimeStamp: .invalid
        )
        var sampleSize = avcc.count
        var sampleBuffer: CMSampleBuffer?
        let sampleStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDescription,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        guard sampleStatus == noErr, let sampleBuffer else { return nil }
        CMSetAttachment(
            sampleBuffer,
            key: kCMSampleAttachmentKey_NotSync,
            value: (frame.keyframe ? kCFBooleanFalse : kCFBooleanTrue),
            attachmentMode: kCMAttachmentMode_ShouldPropagate
        )
        return sampleBuffer
    }

    func handleDecoded(status: OSStatus, imageBuffer: CVImageBuffer?, presentationTime: CMTime) {
        queue.async { [weak self] in
            guard let self, !self.stopped else { return }
            guard status == noErr else {
                self.recordDecodeError()
                os_log("H264Decoder: output status %{public}d", log: Self.log, type: .error, status)
                self.requestKeyframe()
                return
            }
            guard let imageBuffer else {
                self.skipFrameAndRequestKeyframe(reason: "no_image_buffer")
                return
            }
            let width = CVPixelBufferGetWidth(imageBuffer)
            let height = CVPixelBufferGetHeight(imageBuffer)
            var imageDescription: CMVideoFormatDescription?
            guard CMVideoFormatDescriptionCreateForImageBuffer(
                allocator: kCFAllocatorDefault,
                imageBuffer: imageBuffer,
                formatDescriptionOut: &imageDescription
            ) == noErr, let imageDescription else { return }
            let pts = presentationTime.isValid
                ? presentationTime
                : CMClockGetTime(CMClockGetHostTimeClock())
            var timing = CMSampleTimingInfo(
                duration: .invalid,
                presentationTimeStamp: pts,
                decodeTimeStamp: .invalid
            )
            var displayBuffer: CMSampleBuffer?
            let sampleStatus = CMSampleBufferCreateReadyWithImageBuffer(
                allocator: kCFAllocatorDefault,
                imageBuffer: imageBuffer,
                formatDescription: imageDescription,
                sampleTiming: &timing,
                sampleBufferOut: &displayBuffer
            )
            guard sampleStatus == noErr, let displayBuffer else { return }
            let size = CGSize(width: width, height: height)
            self.onDecodedFrame?(displayBuffer, size)
        }
    }

    func consumeMetrics() -> Metrics {
        metricsLock.lock()
        defer { metricsLock.unlock() }
        let metrics = Metrics(
            decodeErrors: decodeErrorCount,
            skipToKeyframe: skipToKeyframeCount,
            lastSkipReason: lastSkipReason
        )
        decodeErrorCount = 0
        skipToKeyframeCount = 0
        lastSkipReason = "none"
        return metrics
    }

    private func recordDecodeError() {
        metricsLock.lock()
        decodeErrorCount += 1
        metricsLock.unlock()
    }

    private func skipFrameAndRequestKeyframe(reason: String) {
        metricsLock.lock()
        skipToKeyframeCount += 1
        lastSkipReason = reason
        metricsLock.unlock()
        requestKeyframe()
    }

    private func requestKeyframe() {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        if now - lastDecodeErrorMs < 250 { return }
        lastDecodeErrorMs = now
        onDecodeError?()
    }
}
