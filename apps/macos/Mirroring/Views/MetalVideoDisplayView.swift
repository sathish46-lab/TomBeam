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
        // Apply aspect-fit scale and offset so the video is not stretched.
        var pos = positions[vid];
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

    private var currentTexture: MTLTexture?
    private var uniformsBuffer: MTLBuffer?
    private let textureLock = NSLock()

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
        uniformsBuffer = device.makeBuffer(length: 16, options: .storageModeShared)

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
        uniformsBuffer = device.makeBuffer(length: 16, options: .storageModeShared)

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
        mtkView.clearColor = MTLClearColor(red: 0.043, green: 0.082, blue: 0.071, alpha: 1.0) // #0B0D12
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
    }

    private let mtkView = MTKView()

    /// Called by the decoder when a new CVPixelBuffer is decoded.
    func enqueue(_ pixelBuffer: CVPixelBuffer) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.enqueue(pixelBuffer)
            }
            return
        }
        guard let texture = textureFromPixelBuffer(pixelBuffer) else { return }
        textureLock.lock()
        currentTexture = texture
        textureLock.unlock()
        mtkView.setNeedsDisplay(mtkView.bounds)
    }

    func clear() {
        if !Thread.isMainThread {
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
        let texSize = texture != nil ? CGSize(width: texture!.width, height: texture!.height) : .zero
        textureLock.unlock()

        // Calculate aspect-fit: fit texture inside view bounds, letterbox/pillarbox the rest.
        let viewSize = view.drawableSize
        var scaleX: Float = 1, scaleY: Float = 1, offX: Float = 0, offY: Float = 0
        if texSize.width > 0 && texSize.height > 0 {
            let viewAspect = viewSize.width / viewSize.height
            let texAspect = texSize.width / texSize.height
            if texAspect > viewAspect {
                // Texture is wider: fit width, letterbox top/bottom
                scaleX = Float(viewSize.width / texSize.width)
                scaleY = scaleX
                offY = Float((viewSize.height - texSize.height * CGFloat(scaleY)) / 2.0 / viewSize.height)
            } else {
                // Texture is taller: fit height, pillarbox left/right
                scaleY = Float(viewSize.height / texSize.height)
                scaleX = scaleY
                offX = Float((viewSize.width - texSize.width * CGFloat(scaleX)) / 2.0 / viewSize.width)
            }
        }

        // Upload uniforms (scaleX, scaleY, offX, offY)
        if let buf = uniformsBuffer {
            let ptr = buf.contents()
            ptr.storeBytes(of: scaleX, as: Float.self)
            ptr.storeBytes(of: scaleY, toByteOffset: 4, as: Float.self)
            ptr.storeBytes(of: offX, toByteOffset: 8, as: Float.self)
            ptr.storeBytes(of: offY, toByteOffset: 12, as: Float.self)
        }

        renderEncoder.label = "Mirroring Frame"
        renderEncoder.setRenderPipelineState(renderPipelineState)
        renderEncoder.setVertexBuffer(uniformsBuffer, offset: 0, index: 0)
        renderEncoder.setFragmentTexture(texture, index: 0)
        renderEncoder.setFragmentSamplerState(sampler, index: 0)
        renderEncoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        renderEncoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}
