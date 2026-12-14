import Foundation

/// Steps one page forward or backward in **position** space.
///
/// This is the identity the `UIPageViewController` data source walks. A global
/// page index is only meaningful inside the pagination that produced it — a
/// chapter laying out mid-turn renumbers every page after it — so handing UIKit
/// an index to hold on to is how "turned one page too far" keeps coming back.
/// `(spineIndex, charOffset)` survives repagination untouched.
///
/// Returns nil at the ends of the book, and whenever the engine cannot answer
/// honestly (the current page has no layout). UIKit reads nil as "no page that
/// way", which is the correct thing to show for an unmeasured neighbour.
@MainActor
protocol PagePositionWalking: AnyObject {
    func positionAfter(_ position: CoreTextReadingPosition) -> CoreTextReadingPosition?
    func positionBefore(_ position: CoreTextReadingPosition) -> CoreTextReadingPosition?
}
