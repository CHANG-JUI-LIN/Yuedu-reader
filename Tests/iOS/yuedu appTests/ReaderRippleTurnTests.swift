import Metal
import Testing
import UIKit
@testable import yuedu_app

@MainActor
struct ReaderRippleTurnTests {
    // MARK: - Motion

    @Test("the ring starts inside the touch and ends past the furthest corner")
    func ringCoversThePageBetweenItsFirstAndLastFrame() {
        let motion = ReaderRippleTurnMotion(aspect: 0.5, origin: CGPoint(x: 0.8, y: 0.25))
        // Furthest corner: bottom left, 0.8 × 0.5 across and 0.75 down.
        #expect(abs(motion.reach - (0.4 * 0.4 + 0.75 * 0.75).squareRoot()) < 1e-9)
        // The whole band is still inside the origin: nothing on the page is touched.
        #expect(motion.radius(progress: 0) == -ReaderRippleTurnMotion.lead)
        // The whole band has left the page: every pixel is the page turned to.
        #expect(abs(motion.radius(progress: 1) - (motion.reach + ReaderRippleTurnMotion.trail)) < 1e-9)
        #expect(motion.radius(progress: -1) == motion.radius(progress: 0))
        #expect(motion.radius(progress: 2) == motion.radius(progress: 1))
        #expect(motion.radius(progress: 0.3) < motion.radius(progress: 0.6))
    }

    @Test("the edge between the two pages fits inside the band on both sides")
    func revealEdgeIsNarrowerThanTheBand() {
        #expect(ReaderRippleTurnMotion.revealSoftness <= ReaderRippleTurnMotion.lead)
        #expect(ReaderRippleTurnMotion.revealSoftness <= ReaderRippleTurnMotion.trail)
    }

    @Test("a turn nobody touched the page for starts on the side a tap for it would land")
    func defaultOriginFollowsTheTurnAndTheReadingDirection() {
        let ltrForward = ReaderRippleTurnMotion.defaultOrigin(direction: .forward, isRTL: false)
        let ltrBackward = ReaderRippleTurnMotion.defaultOrigin(direction: .backward, isRTL: false)
        let rtlForward = ReaderRippleTurnMotion.defaultOrigin(direction: .forward, isRTL: true)
        let rtlBackward = ReaderRippleTurnMotion.defaultOrigin(direction: .backward, isRTL: true)
        #expect(ltrForward.x > 0.5)
        #expect(ltrBackward.x < 0.5)
        #expect(rtlForward == ltrBackward)
        #expect(rtlBackward == ltrForward)
        #expect(ltrForward.y == 0.5)
    }

    @Test("a released page takes time in proportion to what is left of the turn")
    func settleDurationFollowsTheDistanceLeft() {
        let full = ReaderRippleTurnMotion.turnDuration
        #expect(abs(ReaderRippleTurnMotion.settleDuration(from: 0.5, to: 1) - full * 0.5) < 1e-9)
        #expect(abs(ReaderRippleTurnMotion.settleDuration(from: 0.4, to: 0) - full * 0.4) < 1e-9)
        #expect(ReaderRippleTurnMotion.settleDuration(from: 0.99, to: 1) == ReaderRippleTurnMotion.minimumSettleDuration)
    }

    @Test("an origin outside the page is brought to its edge")
    func originIsClampedToThePage() {
        let motion = ReaderRippleTurnMotion(aspect: 0.5, origin: CGPoint(x: 1.4, y: -0.2))
        #expect(motion.origin == CGPoint(x: 1, y: 0))
    }

    // MARK: - A turn with no picture

    @Test("with no turn up, a drag moves nothing and its release lands at once")
    func viewWithoutATurnLandsAtOnce() {
        let view = ReaderRippleTurnView(frame: CGRect(x: 0, y: 0, width: 200, height: 400))
        view.setProgress(0.5)
        var landed = false
        view.run(to: 1, duration: 0.6) { landed = true }
        #expect(landed)
        #expect(!view.isTurning)
        #expect(view.isHidden)
    }

    // MARK: - Drawing

    @Test("a page snapshot is uploaded pixel for pixel, top row first, as BGRA")
    func snapshotUploadsUnchanged() async throws {
        let pipeline = try await ReaderRippleTurnPipeline.make()
        let image = try #require(Self.image(width: 4, height: 2) { context, size in
            UIColor(red: 1, green: 0, blue: 0, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: size.width, height: 1))
            UIColor(red: 0, green: 0, blue: 1, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 1, width: size.width, height: 1))
        }.cgImage)
        let colorSpace = ReaderRippleTurnPipeline.workingColorSpace(for: [image])
        #expect(colorSpace.name == CGColorSpace.sRGB)
        let texture = try #require(pipeline.makeTexture(from: image, colorSpace: colorSpace))
        let bytes = Self.bytes(of: texture)
        #expect(Array(bytes[0..<4]) == [0, 0, 255, 255])
        #expect(Array(bytes[16..<20]) == [255, 0, 0, 255])
    }

    @Test("the first frame is the page being left and the last the page turned to, untouched")
    func firstAndLastFramesAreThePagesThemselves() async throws {
        let pipeline = try await ReaderRippleTurnPipeline.make()
        let pages = try Self.pages(pipeline: pipeline)
        // Origins on the page, on its edge and in its corner; a time that puts the
        // waves at an arbitrary phase.
        for origin in [CGPoint(x: 0.8, y: 0.3), CGPoint(x: 0, y: 0.5), CGPoint(x: 1, y: 1)] {
            let motion = ReaderRippleTurnMotion(aspect: Self.aspect, origin: origin)
            let first = try Self.render(pipeline, pages, motion: motion, progress: 0, time: 1234.567)
            #expect(first == Self.bytes(of: pages.from))
            let last = try Self.render(pipeline, pages, motion: motion, progress: 1, time: 1234.567)
            #expect(last == Self.bytes(of: pages.to))
        }
    }

    @Test("part-way through, the page is turned behind the ring and bent around it")
    func midTurnRevealsBehindTheRing() async throws {
        let pipeline = try await ReaderRippleTurnPipeline.make()
        let pages = try Self.pages(pipeline: pipeline)
        let origin = CGPoint(x: 0.5, y: 0.5)
        let motion = ReaderRippleTurnMotion(aspect: Self.aspect, origin: origin)
        // The ring is a little past the origin and well short of the corners.
        let progress = (ReaderRippleTurnMotion.lead + 0.2)
            / (ReaderRippleTurnMotion.lead + motion.reach + ReaderRippleTurnMotion.trail)
        let frame = try Self.render(pipeline, pages, motion: motion, progress: progress, time: 0)
        let from = Self.bytes(of: pages.from)
        let to = Self.bytes(of: pages.to)
        #expect(frame != from)
        #expect(frame != to)
        // The far corner is ahead of the band: still the page being left.
        #expect(Self.pixel(frame, x: 0, y: 0) == Self.pixel(from, x: 0, y: 0))
        // The origin is behind the ring: the page turned to. Bent and lit, so only
        // its colour family is asserted — the two pages are red and blue.
        let centre = Self.pixel(frame, x: Self.width / 2, y: Self.height / 2)
        #expect(centre[0] > 150)
        #expect(centre[2] < 80)
    }

    @Test("Reduce Motion cross-fades the pages and bends nothing")
    func reduceMotionCrossFades() async throws {
        let pipeline = try await ReaderRippleTurnPipeline.make()
        let pages = try Self.pages(pipeline: pipeline)
        let motion = ReaderRippleTurnMotion(aspect: Self.aspect, origin: CGPoint(x: 0.5, y: 0.5))
        let frame = try Self.render(pipeline, pages, motion: motion, progress: 0.5, time: 3, reduceMotion: true)
        let from = Self.bytes(of: pages.from)
        let to = Self.bytes(of: pages.to)
        for index in stride(from: 0, to: frame.count, by: 4 * 97) {
            for channel in 0..<3 {
                let expected = (Int(from[index + channel]) + Int(to[index + channel])) / 2
                #expect(abs(Int(frame[index + channel]) - expected) <= 1)
            }
        }
    }

    // MARK: - Helpers

    private static let width = 96
    private static let height = 160
    private static let aspect = CGFloat(width) / CGFloat(height)

    private struct Pages {
        let from: any MTLTexture
        let to: any MTLTexture
    }

    /// Two pages no bend can confuse: red and blue, each with a pattern that makes
    /// every pixel differ from its neighbours.
    private static func pages(pipeline: ReaderRippleTurnPipeline) throws -> Pages {
        func page(red: Bool) throws -> any MTLTexture {
            let image = try #require(image(width: width, height: height) { context, size in
                for y in 0..<Int(size.height) {
                    for x in stride(from: 0, to: Int(size.width), by: 4) {
                        let shade = CGFloat((x * 7 + y * 13) % 40) / 255
                        UIColor(
                            red: red ? 0.8 + shade : shade,
                            green: shade,
                            blue: red ? shade : 0.8 + shade,
                            alpha: 1
                        ).setFill()
                        context.fill(CGRect(x: x, y: y, width: 4, height: 1))
                    }
                }
            }.cgImage)
            return try #require(pipeline.makeTexture(
                from: image,
                colorSpace: ReaderRippleTurnPipeline.workingColorSpace(for: [image])
            ))
        }
        return Pages(from: try page(red: true), to: try page(red: false))
    }

    private static func image(
        width: Int,
        height: Int,
        draw: (CGContext, CGSize) -> Void
    ) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        let size = CGSize(width: width, height: height)
        return UIGraphicsImageRenderer(size: size, format: format).image { draw($0.cgContext, size) }
    }

    private static func render(
        _ pipeline: ReaderRippleTurnPipeline,
        _ pages: Pages,
        motion: ReaderRippleTurnMotion,
        progress: CGFloat,
        time: CFTimeInterval,
        reduceMotion: Bool = false
    ) throws -> [UInt8] {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: ReaderRippleTurnPipeline.pixelFormat,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.renderTarget, .shaderRead]
        let target = try #require(pipeline.device.makeTexture(descriptor: descriptor))
        let commandBuffer = try #require(pipeline.commandQueue.makeCommandBuffer())
        pipeline.encode(
            ReaderRippleTurnFrame(motion: motion, progress: progress, time: time, reduceMotion: reduceMotion),
            from: pages.from,
            to: pages.to,
            into: target,
            commandBuffer: commandBuffer
        )
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        #expect(commandBuffer.error == nil)
        return bytes(of: target)
    }

    private static func bytes(of texture: any MTLTexture) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: texture.width * texture.height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            texture.getBytes(
                buffer.baseAddress!,
                bytesPerRow: texture.width * 4,
                from: MTLRegionMake2D(0, 0, texture.width, texture.height),
                mipmapLevel: 0
            )
        }
        return bytes
    }

    /// BGRA.
    private static func pixel(_ bytes: [UInt8], x: Int, y: Int) -> [UInt8] {
        let index = (y * width + x) * 4
        return Array(bytes[index..<index + 4])
    }
}
