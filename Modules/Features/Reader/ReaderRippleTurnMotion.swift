import CoreGraphics
import QuartzCore

/// The shape and pace of a 水波紋 page turn.
///
/// A ring spreads from where the page was touched. Ahead of the ring is the page
/// being left, behind it the page being turned to; a band around the ring bends
/// both like the surface of water.
///
/// Distances are in page heights, so a ring is round on every screen.
struct ReaderRippleTurnMotion: Equatable {
    /// Width over height of the page view.
    let aspect: CGFloat
    /// Where the ring starts, as a fraction of the page view (0,0 is its top left).
    let origin: CGPoint

    /// How far ahead of the ring the water is already disturbed.
    static let lead: CGFloat = 0.06
    /// How far behind the ring the waves take to die away.
    static let trail: CGFloat = 0.42
    /// Distance from one crest to the next.
    static let wavelength: CGFloat = 0.085
    /// Half the width of the edge where one page gives way to the other. No wider
    /// than `lead` or `trail`, or a turn would start or end part-way through it.
    static let revealSoftness: CGFloat = 0.03
    /// The furthest a wave moves what is under it. With `wavelength`, the steepest
    /// a wave bends the page is amplitude × 2π ÷ wavelength: about 0.55 here. Near 1
    /// the text under a crest folds over itself and reads as torn, not as water.
    static let amplitude: CGFloat = 0.0075
    /// How fast the waves run on their own while a finger holds the ring still,
    /// in radians a second.
    static let phaseSpeed: CGFloat = 7

    /// A tapped turn at 1×. The ring crosses the page in about two thirds of it;
    /// the rest is the water settling.
    static let turnDuration: CFTimeInterval = 0.6
    /// The cross-fade played instead when Reduce Motion is on.
    static let reducedMotionDuration: CFTimeInterval = 0.25
    /// The least a released page takes to come to rest, however near it was let go.
    static let minimumSettleDuration: CFTimeInterval = 0.12

    init(aspect: CGFloat, origin: CGPoint) {
        self.aspect = max(aspect, 0.01)
        self.origin = CGPoint(x: min(max(origin.x, 0), 1), y: min(max(origin.y, 0), 1))
    }

    /// Where a turn nobody touched the page for starts (a volume key, a queued
    /// turn): the middle of the edge a tap for that turn would land on.
    static func defaultOrigin(direction: ReaderCoverTurnDirection, isRTL: Bool) -> CGPoint {
        let towardsTrailingEdge = (direction == .forward) != isRTL
        return CGPoint(x: towardsTrailingEdge ? 0.86 : 0.14, y: 0.5)
    }

    /// From the origin to the corner of the page furthest from it.
    var reach: CGFloat {
        let dx = max(origin.x, 1 - origin.x) * aspect
        let dy = max(origin.y, 1 - origin.y)
        return (dx * dx + dy * dy).squareRoot()
    }

    /// The ring's radius. At 0 the whole disturbed band is still inside the origin,
    /// so the frame is the page being left, untouched; at 1 the last of the trail
    /// has passed the furthest corner, so it is the page turned to, untouched.
    func radius(progress: CGFloat) -> CGFloat {
        let clamped = min(max(progress, 0), 1)
        return -Self.lead + clamped * (Self.lead + reach + Self.trail)
    }

    /// How long a released page takes from `progress` to rest at `destination`.
    static func settleDuration(from progress: CGFloat, to destination: CGFloat) -> CFTimeInterval {
        max(minimumSettleDuration, turnDuration * Double(abs(destination - progress)))
    }
}

/// One frame of a 水波紋 turn, as the shader takes it.
///
/// Three `float4`s, so the Swift and Metal layouts agree without padding rules.
struct ReaderRippleTurnFrame: Equatable {
    /// origin.x, origin.y, aspect, ring radius.
    var ring: SIMD4<Float>
    /// progress, wave phase, amplitude, 1 for the Reduce Motion cross-fade.
    var wave: SIMD4<Float>
    /// lead, trail, wavenumber, reveal softness.
    var shape: SIMD4<Float>

    /// - Parameters:
    ///   - progress: 0 is the page being left, 1 the page turned to.
    ///   - time: seconds on the clock the turn runs on; moves the waves along.
    ///   - reduceMotion: cross-fade the two pages and bend nothing.
    init(motion: ReaderRippleTurnMotion, progress: CGFloat, time: CFTimeInterval, reduceMotion: Bool) {
        let clamped = min(max(progress, 0), 1)
        ring = SIMD4(
            Float(motion.origin.x),
            Float(motion.origin.y),
            Float(motion.aspect),
            Float(motion.radius(progress: clamped))
        )
        // Kept within one turn of the circle: a float loses the fraction of a large
        // uptime multiplied through.
        let phase = (time * Double(ReaderRippleTurnMotion.phaseSpeed)).truncatingRemainder(dividingBy: 2 * .pi)
        wave = SIMD4(
            Float(clamped),
            Float(-phase),
            Float(ReaderRippleTurnMotion.amplitude),
            reduceMotion ? 1 : 0
        )
        shape = SIMD4(
            Float(ReaderRippleTurnMotion.lead),
            Float(ReaderRippleTurnMotion.trail),
            Float(2 * CGFloat.pi / ReaderRippleTurnMotion.wavelength),
            Float(ReaderRippleTurnMotion.revealSoftness)
        )
    }
}
