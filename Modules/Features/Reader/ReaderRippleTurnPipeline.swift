import Metal
import UIKit

/// The 水波紋 page turn's shader, compiled for one GPU, and the drawing it does.
///
/// The shader is compiled from the source below when the style is first used
/// rather than shipped as a `.metallib`: the project has no other Metal, and a
/// build machine without the separately installed Metal toolchain could not build
/// a `.metal` file at all. `ReaderRippleTurnTests` compiles this source and draws
/// with it, so a mistake in it fails a test instead of a build.
struct ReaderRippleTurnPipeline: Sendable {
    let device: any MTLDevice
    let commandQueue: any MTLCommandQueue
    let state: any MTLRenderPipelineState

    /// What both pages are uploaded as and what the frame is drawn into. Not an
    /// sRGB format: the page's bytes go through untouched, so a frame that bends
    /// nothing is the page itself.
    static let pixelFormat: MTLPixelFormat = .bgra8Unorm

    enum Failure: Error {
        case noDevice
        case noCommandQueue
        case missingFunction(String)
    }

    /// Compiles the shader. Tens of milliseconds, which Metal spends off the caller's thread.
    static func make(device: (any MTLDevice)? = MTLCreateSystemDefaultDevice()) async throws -> Self {
        guard let device else { throw Failure.noDevice }
        guard let commandQueue = device.makeCommandQueue() else { throw Failure.noCommandQueue }
        let library = try await device.makeLibrary(source: shaderSource, options: nil)
        guard let vertex = library.makeFunction(name: "rippleVertex") else {
            throw Failure.missingFunction("rippleVertex")
        }
        guard let fragment = library.makeFunction(name: "rippleFragment") else {
            throw Failure.missingFunction("rippleFragment")
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "ReaderRippleTurn"
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = pixelFormat
        let state = try await device.makeRenderPipelineState(descriptor: descriptor)
        return Self(device: device, commandQueue: commandQueue, state: state)
    }

    /// The colour space both pages of a turn are drawn in, and the layer showing
    /// them is tagged with: Display P3 when either page carries wide colour (a page
    /// drawn on a P3 screen does), sRGB otherwise.
    static func workingColorSpace(for images: [CGImage]) -> CGColorSpace {
        let isWide = images.contains { $0.colorSpace?.isWideGamutRGB == true }
        // Both are built-in spaces: creating them does not fail.
        return CGColorSpace(name: isWide ? CGColorSpace.displayP3 : CGColorSpace.sRGB)!
    }

    /// A page snapshot as a texture, pixel for pixel.
    @MainActor
    func makeTexture(from image: CGImage, colorSpace: CGColorSpace) -> (any MTLTexture)? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        return SourcePerfTrace.span(
            "reader.rippleTurn.upload",
            "main=\(Thread.isMainThread) bytes=\(width * height * 4)",
            thresholdMs: 4
        ) {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: Self.pixelFormat,
                width: width,
                height: height,
                mipmapped: false
            )
            descriptor.usage = .shaderRead
            guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
            // BGRA, as `pixelFormat` stores it.
            let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            guard let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else { return nil }
            context.setBlendMode(.copy)
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let bytes = context.data else { return nil }
            texture.replace(
                region: MTLRegionMake2D(0, 0, width, height),
                mipmapLevel: 0,
                withBytes: bytes,
                bytesPerRow: context.bytesPerRow
            )
            return texture
        }
    }

    /// Draws one frame of the turn into `target`.
    @MainActor
    func encode(
        _ frame: ReaderRippleTurnFrame,
        from: any MTLTexture,
        to: any MTLTexture,
        into target: any MTLTexture,
        commandBuffer: any MTLCommandBuffer
    ) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        // Every pixel is written, so there is nothing to clear or keep.
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setRenderPipelineState(state)
        encoder.setFragmentTexture(from, index: 0)
        encoder.setFragmentTexture(to, index: 1)
        var uniforms = frame
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ReaderRippleTurnFrame>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct RippleVertex {
        float4 position [[position]];
        float2 uv;
    };

    // Mirrors ReaderRippleTurnFrame.
    struct RippleFrame {
        float4 ring;   // origin.x, origin.y, aspect, ring radius
        float4 wave;   // progress, phase, amplitude, reduce motion
        float4 shape;  // lead, trail, wavenumber, reveal softness
    };

    // One triangle that covers the view; uv (0,0) is the page's top left.
    vertex RippleVertex rippleVertex(uint vertexID [[vertex_id]]) {
        float2 corner = float2((vertexID << 1) & 2, vertexID & 2);
        RippleVertex out;
        out.position = float4(corner * 2.0 - 1.0, 0.0, 1.0);
        out.uv = float2(corner.x, 1.0 - corner.y);
        return out;
    }

    fragment float4 rippleFragment(
        RippleVertex in [[stage_in]],
        texture2d<float> fromPage [[texture(0)]],
        texture2d<float> toPage [[texture(1)]],
        constant RippleFrame &frame [[buffer(0)]]
    ) {
        constexpr sampler pageSampler(filter::linear, address::clamp_to_edge);
        float2 uv = in.uv;
        float progress = frame.wave.x;

        if (frame.wave.w > 0.5) {
            float4 crossFade = mix(fromPage.sample(pageSampler, uv), toPage.sample(pageSampler, uv), progress);
            return float4(crossFade.rgb, 1.0);
        }

        float aspect = frame.ring.z;
        float lead = frame.shape.x;
        float trail = frame.shape.y;
        float softness = frame.shape.w;

        // In page heights, so the ring is round.
        float2 fromOrigin = (uv - frame.ring.xy) * float2(aspect, 1.0);
        float reach = length(fromOrigin);
        float2 outward = reach > 0.00001 ? fromOrigin / reach : float2(0.0);

        // Positive ahead of the ring, negative behind it.
        float offset = reach - frame.ring.w;
        float ahead = 1.0 - smoothstep(0.0, lead, offset);
        float behind = 1.0 - smoothstep(0.0, trail, -offset);
        // Exactly 0 outside the band, which is what leaves the first and last
        // frames of a turn untouched.
        float band = ahead * behind * behind;

        // A ring's energy spreads as it widens.
        float spread = 1.0 / (1.0 + 1.5 * reach);
        float angle = frame.shape.z * offset + frame.wave.y;
        float height = band * spread * sin(angle);
        float slope = band * spread * cos(angle);

        float2 bend = outward * (frame.wave.z * height);
        bend.x /= aspect;
        float2 bent = uv + bend;

        float revealed = 1.0 - smoothstep(-softness, softness, offset);
        float4 page = mix(fromPage.sample(pageSampler, bent), toPage.sample(pageSampler, bent), revealed);

        // Light on the slope facing it, shade on the other: what makes the bend
        // read as a surface on a page that is one flat colour.
        float light = slope * 0.18;
        float3 lit = page.rgb * (1.0 + light) + max(light, 0.0) * 0.18;
        return float4(saturate(lit), 1.0);
    }
    """
}

/// The pipeline every 水波紋 turn in the app draws with, compiled once.
@MainActor
enum ReaderRippleTurnPipelineCache {
    private(set) static var pipeline: ReaderRippleTurnPipeline?
    private static var isPreparing = false
    private static var hasFailed = false

    /// Starts compiling the shader if nobody has. A turn asked for before it is
    /// ready lands without an animation.
    static func prepare() {
        guard pipeline == nil, !isPreparing, !hasFailed else { return }
        isPreparing = true
        Task {
            do {
                pipeline = try await ReaderRippleTurnPipeline.make()
            } catch {
                // Not retried: the same device and the same source fail the same way.
                hasFailed = true
                AppLogger.render("[RippleTurn] pipeline unavailable, turns land without animation", error: error)
            }
            isPreparing = false
        }
    }
}
