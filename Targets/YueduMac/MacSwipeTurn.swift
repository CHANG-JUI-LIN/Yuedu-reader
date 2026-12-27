//
//  MacSwipeTurn.swift
//  Yuedu Mac
//

import AppKit

/// Turns one page for each two-finger swipe on a trackpad or a Magic Mouse. A swipe's scroll events
/// add up until they have gone far enough one way; the rest of that swipe, and its glide, turn
/// nothing more.
@MainActor
struct MacSwipeTurn {
    /// The way the page goes: `next` is the page at the right, or below in a book turned downwards.
    enum Direction { case previous, next }

    private var travelled = CGVector.zero
    private var hasTurned = false

    /// How far a swipe goes before it turns the page.
    private static let threshold: CGFloat = 40

    /// The page `event` turns to, if it turns one. `isVertical` takes swipes up and down.
    mutating func turn(for event: NSEvent, isVertical: Bool = false) -> Direction? {
        guard event.hasPreciseScrollingDeltas else {
            // A wheel has no swipes: each notch is a turn, along its own axis.
            let delta = isVertical ? event.scrollingDeltaY : event.scrollingDeltaX
            return delta == 0 ? nil : delta < 0 ? .next : .previous
        }
        if event.phase == .began || event.phase == .mayBegin {
            travelled = .zero
            hasTurned = false
        }
        guard event.momentumPhase.isEmpty, !hasTurned else { return nil }
        travelled.dx += event.scrollingDeltaX
        travelled.dy += event.scrollingDeltaY
        let along = isVertical ? travelled.dy : travelled.dx
        let across = isVertical ? travelled.dx : travelled.dy
        guard abs(along) >= Self.threshold, abs(along) > abs(across) else { return nil }
        hasTurned = true
        return along < 0 ? .next : .previous
    }
}
