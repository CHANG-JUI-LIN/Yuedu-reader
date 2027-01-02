import CoreGraphics
import Foundation
import QuartzCore
import UIKit

// MARK: - ReaderSpineSource

/// What the card transition needs of a book standing spine-out on the shelf. Its frame, upright,
/// is the `ReaderTransitionSource`'s; this is the rest.
struct ReaderSpineSource {
    /// How far the spine leans on its neighbour now, in radians; 0 when it stands straight.
    let lean: @MainActor () -> CGFloat
    /// The spine as the shelf draws it, at the size it has now.
    let image: @MainActor (CGSize) -> UIImage?
    /// Empties the book's place on the shelf while the transition carries the book.
    let setLifted: @MainActor (Bool) -> Void
}

// MARK: - ReaderSpineLead

/// The part of opening a book from the 書脊 shelf that comes before the card transition: the
/// book is pulled out of the row, then turned until its cover faces the reader. From there the
/// card transition plays as it does from any cover, out of `facingFrame`.
///
/// One progress runs over both parts, `0` on the shelf to `1` open, so an edge swipe scrubs
/// the whole way and can reverse anywhere. The first `share` of it is the lead.
struct ReaderSpineLead: Equatable {
    /// The spine on the shelf, upright, in the transition's container.
    let spineFrame: CGRect
    /// Radians, negative leaning left, about the spine's bottom-left corner.
    let lean: CGFloat
    /// Where the turned book's cover faces the reader, and the card transition takes over.
    let facingFrame: CGRect
    let direction: ReaderBookOpeningDirection

    static let share: CGFloat = 0.35
    /// The card transition moves nothing before this progress (`ReaderCardVisualState`'s frame
    /// phase), so the lead hands over at it and may overlap what comes before.
    static let cardStart: CGFloat = 0.02

    private static let pulledRise: CGFloat = 0.34
    private static let pulledScale: CGFloat = 1.12
    private static let pulledShift: CGFloat = 4

    /// A 2:3 cover held up a little above the middle of the screen.
    static func facingFrame(in full: CGRect) -> CGRect {
        let height = min(max(full.width, full.height) * 0.36, full.height * 0.6)
        let width = height * 2 / 3
        return CGRect(
            x: full.midX - width / 2,
            y: full.minY + full.height * 0.47 - height / 2,
            width: width,
            height: height
        )
    }

    // MARK: Progress

    enum Part: Equatable {
        /// `0` on the shelf, `1` facing the reader.
        case lead(CGFloat)
        /// The card transition's own progress.
        case card(CGFloat)
    }

    static func part(at progress: CGFloat) -> Part {
        let q = ReaderCardTransitionMath.clampProgress(progress)
        if q < share { return .lead(q / share) }
        return .card(cardStart + (1 - cardStart) * (q - share) / (1 - share))
    }

    private static func progress(ofCard card: CGFloat) -> CGFloat {
        share + (1 - share) * max(card - cardStart, 0) / (1 - cardStart)
    }

    // MARK: Timeline

    static let openingDuration = DSAnimation.readerSpineLeadDuration
        - DSAnimation.readerSpineLeadOverlap
        + DSAnimation.readerBookTransitionDuration

    /// When a tapped close, on the card transition's own curve, has the cover back at
    /// `facingFrame`.
    private static let closingHandoff: TimeInterval =
        DSAnimation.readerBookTransitionDuration * (1 - pow(Double(cardStart), 1.0 / 3.0))

    static let closingDuration = closingHandoff + DSAnimation.readerSpineReturnDuration

    /// Progress after `timeFraction` of a tapped open.
    static func openingProgress(timeFraction: CGFloat) -> CGFloat {
        let time = Double(ReaderCardTransitionMath.clampProgress(timeFraction)) * openingDuration
        if time < DSAnimation.readerSpineLeadDuration {
            return share * CGFloat(time / DSAnimation.readerSpineLeadDuration)
        }
        let cardTime = time - DSAnimation.readerSpineLeadDuration + DSAnimation.readerSpineLeadOverlap
        return progress(ofCard: ReaderCardTransitionMath.openingProgress(
            timeFraction: CGFloat(cardTime / DSAnimation.readerBookTransitionDuration)
        ))
    }

    /// Fraction of the way closed after `timeFraction` of a tapped close.
    static func closingProgress(timeFraction: CGFloat) -> CGFloat {
        let time = Double(ReaderCardTransitionMath.clampProgress(timeFraction)) * closingDuration
        if time < closingHandoff {
            return 1 - progress(ofCard: 1 - ReaderCardTransitionMath.closingProgress(
                timeFraction: CGFloat(time / DSAnimation.readerBookTransitionDuration)
            ))
        }
        let back = CGFloat((time - closingHandoff) / DSAnimation.readerSpineReturnDuration)
        return 1 - share * (1 - ReaderCardTransitionMath.clampProgress(back))
    }

    // MARK: Pose

    /// The book in the lead: a box seen from the front, its spine and its cover meeting at the
    /// hinge, the edge it turns about.
    struct Pose: Equatable {
        var hinge: CGPoint
        var coverSize: CGSize
        var spineSize: CGSize
        /// Radians the book leans.
        var roll: CGFloat
        /// Radians left to turn: a quarter turn shows the spine alone, 0 the cover alone.
        var turn: CGFloat
        var coverShade: CGFloat
        var spineShade: CGFloat
        /// The pulled-out book's own shadow on the shelf; the card's shadow takes over from it.
        var spineShadow: CGFloat
        var cardShadow: CGFloat
    }

    /// `1` when the cover is on the hinge's right, `-1` for a book bound on the right.
    private var side: CGFloat { direction == .leftSpine ? 1 : -1 }

    func pose(at leadProgress: CGFloat) -> Pose {
        let a = ReaderCardTransitionMath.clampProgress(leadProgress)
        let pullInverse = 1 - ReaderCardTransitionMath.phase(a, in: 0...0.5)
        let pulled = 1 - pullInverse * pullInverse * pullInverse
        let turned = ReaderCardTransitionMath.openingProgress(
            timeFraction: ReaderCardTransitionMath.phase(a, in: 0.34...1)
        )

        // The spine edge the cover hangs on, where the lean puts it.
        let hingeX = direction == .leftSpine ? spineFrame.width : 0
        let halfHeight = spineFrame.height / 2
        let start = CGPoint(
            x: spineFrame.minX + hingeX * cos(lean) + halfHeight * sin(lean),
            y: spineFrame.maxY + hingeX * sin(lean) - halfHeight * cos(lean)
        )
        let out = CGPoint(
            x: start.x + side * Self.pulledShift,
            y: start.y - spineFrame.height * Self.pulledRise
        )
        let facing = CGPoint(
            x: direction == .leftSpine ? facingFrame.minX : facingFrame.maxX,
            y: facingFrame.midY
        )
        func travel(_ from: CGFloat, _ through: CGFloat, _ to: CGFloat) -> CGFloat {
            ReaderCardTransitionMath.lerp(ReaderCardTransitionMath.lerp(from, through, pulled), to, turned)
        }
        let height = travel(spineFrame.height, spineFrame.height * Self.pulledScale, facingFrame.height)
        return Pose(
            hinge: CGPoint(x: travel(start.x, out.x, facing.x), y: travel(start.y, out.y, facing.y)),
            coverSize: CGSize(width: height * facingFrame.width / max(facingFrame.height, 1), height: height),
            spineSize: CGSize(width: spineFrame.width * height / max(spineFrame.height, 1), height: height),
            roll: lean * (1 - pulled),
            turn: (1 - turned) * .pi / 2,
            coverShade: 0.45 * (1 - turned),
            spineShade: 0.5 * turned,
            spineShadow: 0.42 * pulled * (1 - turned),
            cardShadow: turned
        )
    }

    /// The cover turning into view. Applied to a layer anchored on the hinge.
    func coverTransform(_ pose: Pose) -> CATransform3D {
        transform(roll: pose.roll, turn: side * pose.turn)
    }

    /// The spine turning out of view, a quarter turn behind the cover.
    func spineTransform(_ pose: Pose) -> CATransform3D {
        transform(roll: pose.roll, turn: side * (pose.turn - .pi / 2))
    }

    private func transform(roll: CGFloat, turn: CGFloat) -> CATransform3D {
        var transform = CATransform3DIdentity
        transform.m34 = -1 / 900
        transform = CATransform3DRotate(transform, roll, 0, 0, 1)
        return CATransform3DRotate(transform, turn, 0, 1, 0)
    }
}
