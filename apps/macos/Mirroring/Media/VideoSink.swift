import CoreVideo
import Foundation

/// Sink for decoded video frames. Implemented by the Metal renderer.
protocol VideoSink: AnyObject {
    func enqueue(_ pixelBuffer: CVPixelBuffer)
    func clear()
}
