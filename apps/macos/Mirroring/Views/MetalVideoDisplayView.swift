import CoreMedia
import CoreVideo
import Metal
import MetalKit
import QuartzCore
import os

/// MTKView-backed Metal renderer for decoded H.264 frames.
/// Receives CVPixelBuffers (BGRA) from VideoToolbox, uploads via CVMetalTextureCache,
/// and draws aspect-fit into the view.
final class MetalVideoDisplayView: NSView, VideoSink {
    private static let log = OSLog(subsystem: "com.mirroring.macos", category: "MetalVideo")

    /// Inline Metal shader source (compiled at runtime so no .metal file/project edit is needed).
    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct Uniforms {
        float2 scale;
        float2 offset;
    };

    struct VertexOut {
        float4 position [[position]];
        float2 texCoord;
    };

    vertex VertexOut vertex_pass_through(uint vid [[vertex_id]],
                                         constant Uniforms& uniforms [[buffer(0)]]) {
        const float4 positions[4] = {
            float4(-1.0, -1.0, 0.0, 1.0),
            float4(1.0, -1.0, 0.0, 1.0),
            float4(-1.0, 1.0, 0.0, 1.0),
            float4(1.0, 1.0, 0.0, 1.0)
        };
        const float2 texCoords[4] = {
            float2(0.0, 1.0),
            float2(1.0, 1.0),
            float2(0.0, 0.0),
            float2(1.0, 0.0)
        };
        VertexOut out;
        float4 pos = positions[vid];
        pos.x = pos.x * uniforms.scale.x + uniforms.offset.x;
        pos.y = pos.y * uniforms.scale.y + uniforms.offset.y;
        out.position = pos;
        out.texCoord = texCoords[vid];
        return out;
    }

    fragment float4 fragment_sample(VertexOut in [[stage_in]],
                                    texture2d<float> tex [[texture(0)]],
                                    sampler s [[sampler(0)]]) {
        return tex.sample(s, in.texCoord);
    }
    """

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let textureCache: CVMetalTextureCache
    private let renderPipelineState: MTLRenderPipelineState
    private let sampler: MTLSamplerState

    private struct Uniforms {
        var scaleX: Float
        var scaleY: Float
        var offX: Float
        var offY: Float
    }

    private var currentTexture: MTLTexture?
    private let textureLock = NSLock()
    private let frameLock = NSLock()
    private var pendingPixelBuffer: CVPixelBuffer?
    private var drainScheduled = false

    override init(frame frameRect: NSRect) {
        guard let device = MTLCreateSystemDefaultDevice() else {
            fatalError("Metal is not available on this device")
        }
        self.device = device
        self.commandQueue = device.makeCommandQueue()!
        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
        self.textureCache = cache!

        let pipelineDescriptor = MTLRenderPipelineDescriptor()
        pipelineDescriptor.label = "Mirroring Pass-Through"
        do {
            let library = try device.makeLibrary(source: Self.shaderSource, options: nil)
            pipelineDescriptor.vertexFunction = library.makeFunction(name: "vertex_pass_through")
            pipelineDescriptor.fragmentFunction = library.makeFunction(name: "fragment_sample")
        } catch {
            fatalError("Failed to compile Metal shaders: \(error)")
        }
        pipelineDescriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        pipelineDescriptor.colorAttachments[0].isBlendingEnabled = false
        self.renderPipelineState = try! device.makeRenderPipelineState(descriptor: pipelineDescriptor)

        let samplerDescriptor = MTLSamplerDescriptor()
        samplerDescriptor.minFilter = .linear
        samplerDescriptor.magFilter = .linear
        samplerDescriptor.sAddressMode = .clampToEdge
        samplerDescriptor.tAddressMode = .clampToEdge
        self.sampler = device.makeSamplerState(descriptor: samplerDescriptor)!

        super.init(frame: frameRect)
        commonInit()
    }

    required init?(coder: NSCoder) {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        self.device = device
        self.commandQueue = device.makeCommandQueue()!
        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
        self.textureCache = cache!

        let pipelineDescriptor = MTLRenderPipelineDescriptor()
        pipelineDescriptor.label = "Mirroring Pass-Through"
        do {
            let library = try device.makeLibrary(source: Self.shaderSource, options: nil)
            pipelineDescriptor.vertexFunction = library.makeFunction(name: "vertex_pass_through")
            pipelineDescriptor.fragmentFunction = library.makeFunction(name: "fragment_sample")
        } catch {
            return nil
        }
        pipelineDescriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        pipelineDescriptor.colorAttachments[0].isBlendingEnabled = false
        self.renderPipelineState = try! device.makeRenderPipelineState(descriptor: pipelineDescriptor)

        let samplerDescriptor = MTLSamplerDescriptor()
        samplerDescriptor.minFilter = .linear
        samplerDescriptor.magFilter = .linear
        samplerDescriptor.sAddressMode = .clampToEdge
        samplerDescriptor.tAddressMode = .clampToEdge
        self.sampler = device.makeSamplerState(descriptor: samplerDescriptor)!

        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        addSubview(mtkView)
        mtkView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            mtkView.leadingAnchor.constraint(equalTo: leadingAnchor),
            mtkView.trailingAnchor.constraint(equalTo: trailingAnchor),
            mtkView.topAnchor.constraint(equalTo: topAnchor),
            mtkView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        mtkView.device = device
        mtkView.delegate = self
        mtkView.enableSetNeedsDisplay = true
        mtkView.isPaused = true
        mtkView.framebufferOnly = false
        mtkView.clearColor = MTLClearColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 1.0)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
    }

    private let mtkView = MTKView()

    /// Called by the decoder for every decoded frame. Keeps only the newest
    /// pending frame so a busy main thread drops stale frames instead of
    /// building an ever-growing display backlog.
    func enqueue(_ pixelBuffer: CVPixelBuffer) {
        frameLock.lock()
        pendingPixelBuffer = pixelBuffer
        let shouldSchedule = !drainScheduled
        if shouldSchedule { drainScheduled = true }
        frameLock.unlock()
        if shouldSchedule {
            DispatchQueue.main.async { [weak self] in
                self?.renderLatest()
            }
        }
    }

    private func renderLatest() {
        frameLock.lock()
        let pixelBuffer = pendingPixelBuffer
        pendingPixelBuffer = nil
        drainScheduled = false
        frameLock.unlock()
        guard let pixelBuffer, let texture = textureFromPixelBuffer(pixelBuffer) else { return }
        textureLock.lock()
        currentTexture = texture
        textureLock.unlock()
        mtkView.setNeedsDisplay(mtkView.bounds)
    }

    func clear() {
        frameLock.lock()
        pendingPixelBuffer = nil
        frameLock.unlock()
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.clear() }
            return
        }
        textureLock.lock()
        currentTexture = nil
        textureLock.unlock()
        mtkView.setNeedsDisplay(mtkView.bounds)
    }

    private func textureFromPixelBuffer(_ pixelBuffer: CVPixelBuffer) -> MTLTexture? {
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        var cvTexture: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            textureCache,
            pixelBuffer,
            nil,
            .bgra8Unorm,
            width,
            height,
            0,
            &cvTexture
        )
        guard status == kCVReturnSuccess, let cvTexture else { return nil }
        return CVMetalTextureGetTexture(cvTexture)
    }
}

extension MetalVideoDisplayView: MTKViewDelegate {
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        // No per-drawable-state to reset.
    }

    func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable,
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let renderEncoder = commandBuffer.makeRenderCommandEncoder(
                  descriptor: view.currentRenderPassDescriptor!) else { return }

        textureLock.lock()
        let texture = currentTexture
        textureLock.unlock()

        let viewSize = view.drawableSize
        let textureWidth = texture?.width ?? 0
        let textureHeight = texture?.height ?? 0
        var uniforms = Uniforms(scaleX: 1, scaleY: 1, offX: 0, offY: 0)
        if textureWidth > 0, textureHeight > 0, viewSize.width > 0, viewSize.height > 0 {
            let viewAspect = Float(viewSize.width / viewSize.height)
            let textureAspect = Float(CGFloat(textureWidth) / CGFloat(textureHeight))
            if textureAspect > viewAspect {
                uniforms.scaleY = viewAspect / textureAspect
            } else if textureAspect < viewAspect {
                uniforms.scaleX = textureAspect / viewAspect
            }
        }

        renderEncoder.label = "Mirroring Frame"
        renderEncoder.setRenderPipelineState(renderPipelineState)
        renderEncoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        renderEncoder.setFragmentTexture(texture, index: 0)
        renderEncoder.setFragmentSamplerState(sampler, index: 0)
        renderEncoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        renderEncoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}
