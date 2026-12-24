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

/// Hardware H.264 decoder using VideoToolbox. Converts decoded images into
/// CMSampleBuffers ready for AVSampleBufferDisplayLayer.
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

    var onDecodedFrame: ((CMSampleBuffer, CGSize) -> Void)?
    var onDecodeError: (() -> Void)?

    init() {
        queue.setSpecific(key: queueKey, value: ())
    }

    func decode(_ frame: VideoFrame) {
        queue.async { [weak self] in
            self?.decodeOnQueue(frame)
        }
    }

    func reset() {
        queue.async { [weak self] in
            self?.teardownSession()
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.stopped = true
            self.teardownSession()
            self.onDecodedFrame = nil
            self.onDecodeError = nil
        }
    }

    private func decodeOnQueue(_ frame: VideoFrame) {
        guard !stopped else { return }
        for nal in frame.nals {
            switch H264Nal.type(nal) {
            case 7: sps = nal
            case 8: pps = nal
            default: break
            }
        }
        if frame.keyframe || formatDescription == nil {
            guard let sps, let pps else {
                requestKeyframe()
                return
            }
            if formatDescription == nil || !hasCurrentParameterSets(sps: sps, pps: pps) {
                if !rebuildSession(sps: sps, pps: pps) {
                    requestKeyframe()
                    return
                }
            }
        }
        guard let session, let formatDescription else {
            requestKeyframe()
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
            requestKeyframe()
            return
        }
        let status = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sampleBuffer,
            flags: [],
            frameRefcon: nil,
            infoFlagsOut: nil
        )
        if status != noErr {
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
        var newSession: VTDecompressionSession?
        let createStatus = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: newDescription,
            decoderSpecification: nil,
            imageBufferAttributes: attributes as CFDictionary,
            outputCallback: &callbackRecord,
            decompressionSessionOut: &newSession
        )
        guard createStatus == noErr, let newSession else {
            os_log("H264Decoder: session create failed %{public}d", log: Self.log, type: .error, createStatus)
            return false
        }
        formatDescription = newDescription
        session = newSession
        os_log("H264Decoder: VideoToolbox session ready %{public}dx%{public}d",
               log: Self.log, type: .info,
               CMVideoFormatDescriptionGetDimensions(newDescription).width,
               CMVideoFormatDescriptionGetDimensions(newDescription).height)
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
            guard status == noErr, let imageBuffer else {
                if status != noErr {
                    os_log("H264Decoder: output status %{public}d", log: Self.log, type: .error, status)
                }
                self.requestKeyframe()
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
            self.onDecodedFrame?(displayBuffer, CGSize(width: width, height: height))
        }
    }

    private func requestKeyframe() {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        if now - lastDecodeErrorMs < 250 { return }
        lastDecodeErrorMs = now
        onDecodeError?()
    }
}
