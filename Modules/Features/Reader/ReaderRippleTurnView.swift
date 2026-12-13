import Metal
import QuartzCore
import UIKit

/// Draws a 水波紋 page turn over the pages it turns between.
///
/// It sits above every page of the page view controller, hidden until a turn
/// begins. A turn is two snapshots and a progress: `begin` puts the page being
/// left on screen, `setProgress` follows a finger, `run` plays the rest, and
/// `end` takes the view away once the real page is underneath.
///
/// Every frame is presented inside the Core Animation transaction that is open
/// when it is drawn, so the view appears, and later disappears, in the same
/// refresh as the page swap under it.
@MainActor
final class ReaderRippleTurnView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }

    private var metalLayer: CAMetalLayer? { layer as? CAMetalLayer }

    private struct Turn {
        let pipeline: ReaderRippleTurnPipeline
        let from: any MTLTexture
        let to: any MTLTexture
        let motion: ReaderRippleTurnMotion
        let reduceMotion: Bool
        var progress: CGFloat = 0
        var run: Run?
    }

    private struct Run {
        let startProgress: CGFloat
        let endProgress: CGFloat
        /// On the layer's own clock, which `ReaderTurnLayerClock` speeds up when
        /// the next tap of a burst lands.
        let startTime: CFTimeInterval
        let duration: CFTimeInterval
        let completion: () -> Void
    }

    private var turn: Turn?
    private var displayLink: CADisplayLink?

    var isTurning: Bool { turn != nil }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isHidden = true
        isUserInteractionEnabled = false
        isOpaque = true
        // A picture of the pages, which VoiceOver reads from the pages themselves.
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        metalLayer?.pixelFormat = ReaderRippleTurnPipeline.pixelFormat
        metalLayer?.framebufferOnly = true
        metalLayer?.isOpaque = true
        metalLayer?.presentsWithTransaction = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        resizeDrawable()
    }

    private func resizeDrawable() {
        guard let metalLayer else { return }
        let scale = window?.screen.scale ?? traitCollection.displayScale
        metalLayer.contentsScale = scale
        let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        if size.width >= 1, size.height >= 1, metalLayer.drawableSize != size {
            metalLayer.drawableSize = size
        }
    }

    /// Puts the page being left on screen, ready to turn.
    ///
    /// - Parameter origin: where the ring starts, in this view's coordinates.
    /// - Returns: false when there is nothing to draw with (the shader is still
    ///   compiling, or the GPU refused a texture); the caller lands the turn
    ///   without an animation.
    func begin(from: UIImage, to: UIImage, origin: CGPoint, reduceMotion: Bool) -> Bool {
        endTurn()
        guard let pipeline = ReaderRippleTurnPipelineCache.pipeline,
              let metalLayer,
              bounds.width >= 1, bounds.height >= 1,
              let fromImage = from.cgImage,
              let toImage = to.cgImage else { return false }
        let colorSpace = ReaderRippleTurnPipeline.workingColorSpace(for: [fromImage, toImage])
        guard let fromTexture = pipeline.makeTexture(from: fromImage, colorSpace: colorSpace),
              let toTexture = pipeline.makeTexture(from: toImage, colorSpace: colorSpace) else {
            AppLogger.render("[RippleTurn] page texture unavailable, turn lands without animation")
            return false
        }
        metalLayer.device = pipeline.device
        metalLayer.colorspace = colorSpace
        resizeDrawable()
        turn = Turn(
            pipeline: pipeline,
            from: fromTexture,
            to: toTexture,
            motion: ReaderRippleTurnMotion(
                aspect: bounds.width / bounds.height,
                origin: CGPoint(x: origin.x / bounds.width, y: origin.y / bounds.height)
            ),
            reduceMotion: reduceMotion
        )
        isHidden = false
        draw(at: localTime(CACurrentMediaTime()))
        let link = DisplayLinkProxy.displayLink(
            target: self,
            selector: #selector(tick(_:)),
            preferredFPS: ReaderSlideTurnAnimation.frameRateRange
        )
        link.add(to: .main, forMode: .common)
        displayLink = link
        return true
    }

    /// Follows a finger: 0 is the page being left, 1 the page turned to.
    func setProgress(_ progress: CGFloat) {
        guard turn != nil, turn?.run == nil else { return }
        turn?.progress = min(max(progress, 0), 1)
    }

    /// Plays the turn from where it stands to `endProgress`, then calls `completion`.
    ///
    /// The view stays up, on its last frame, until `end()`.
    func run(to endProgress: CGFloat, duration: CFTimeInterval, completion: @escaping () -> Void) {
        guard let current = turn else {
            completion()
            return
        }
        turn?.run = Run(
            startProgress: current.progress,
            endProgress: endProgress,
            startTime: localTime(CACurrentMediaTime()),
            duration: max(duration, 0.001),
            completion: completion
        )
    }

    /// Takes the view away and lets go of both pages.
    func end() {
        endTurn()
    }

    private func endTurn() {
        displayLink?.invalidate()
        displayLink = nil
        turn = nil
        isHidden = true
    }

    private func localTime(_ mediaTime: CFTimeInterval) -> CFTimeInterval {
        layer.convertTime(mediaTime, from: nil)
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let current = turn else {
            endTurn()
            return
        }
        // The time this frame reaches the screen, not the time it is drawn.
        let now = localTime(link.targetTimestamp)
        if let run = current.run {
            let fraction = min(max((now - run.startTime) / run.duration, 0), 1)
            turn?.progress = run.startProgress + (run.endProgress - run.startProgress) * fraction
            if fraction >= 1 {
                // The link stops here; `completion` puts the real page underneath
                // and calls `end()`, all before this refresh is committed.
                displayLink?.invalidate()
                displayLink = nil
                turn?.run = nil
                run.completion()
                return
            }
        }
        draw(at: now)
    }

    private func draw(at time: CFTimeInterval) {
        guard let turn, let drawable = metalLayer?.nextDrawable(),
              let commandBuffer = turn.pipeline.commandQueue.makeCommandBuffer() else { return }
        let frame = ReaderRippleTurnFrame(
            motion: turn.motion,
            progress: turn.progress,
            time: time,
            reduceMotion: turn.reduceMotion
        )
        turn.pipeline.encode(frame, from: turn.from, to: turn.to, into: drawable.texture, commandBuffer: commandBuffer)
        commandBuffer.commit()
        // `presentsWithTransaction`: the frame joins the transaction open now.
        commandBuffer.waitUntilScheduled()
        drawable.present()
    }
}
