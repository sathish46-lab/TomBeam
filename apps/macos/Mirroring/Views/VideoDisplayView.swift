import AppKit
import AVFoundation
import CoreMedia

/// NSView backed by AVSampleBufferDisplayLayer for decoding/rendering H.264 frames
/// produced by VideoToolbox without WebRTC.
final class VideoDisplayView: NSView {
    private let displayLayer = AVSampleBufferDisplayLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = NSColor.black.cgColor
        layer = displayLayer
    }

    override func makeBackingLayer() -> CALayer {
        displayLayer
    }

    override var isOpaque: Bool { true }

    func enqueue(_ sampleBuffer: CMSampleBuffer) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.enqueue(sampleBuffer)
            }
            return
        }
        if displayLayer.status == .failed {
            displayLayer.flush()
        }
        displayLayer.enqueue(sampleBuffer)
    }

    func clear() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.clear()
            }
            return
        }
        displayLayer.flush()
        displayLayer.flushAndRemoveImage()
    }
}
