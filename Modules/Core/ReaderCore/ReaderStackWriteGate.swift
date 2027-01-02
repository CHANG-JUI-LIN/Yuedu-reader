import Foundation

/// A non-animated write to `UIPageViewController.setViewControllers`, requested
/// while something else may already own the page stack.
///
/// Cases are ordered by priority, not by arrival: see `ReaderStackWriteGate.drain()`.
enum ReaderStackWrite: Equatable {
    /// A chapter layout landed; re-place the current reading position against it.
    case chapterReady
    /// The theme or the spread mode changed; re-place the current reading position
    /// with pages drawn the new way. Replayed exactly like `chapterReady`.
    case appearance
    /// A tapped in-content link resolved to a page.
    case link(page: Int)
    /// The Navigator handed down a new destination (TOC jump, restore, TTS anchor).
    case externalTarget
    /// The renderer committed a re-layout (a setting changed here or arrived through
    /// iCloud sync) and is waiting for the page showing it to be acknowledged.
    case visibleRefresh
}

enum ReaderStackWriteDecision: Equatable {
    case performNow
    case deferred
}

/// Owns the single question "may the page stack be rewritten right now?".
///
/// `setViewControllers` must not run while UIKit owns the page stack — inside a
/// gesture-driven transition, or during an animation we started. On the `.scroll`
/// transition style that backs the slide page turn, a write landing inside
/// `didFinishAnimating` re-seeds `_UIQueuingScrollView` while it is still unwinding
/// the just-finished scroll; the visible page then comes out one further along than
/// the user asked for. The `.pageCurl` style corrupts its front/back/under-page
/// bookkeeping the same way.
///
/// Before this type the reader kept four separate flags for this
/// (`activeCurlTransitionCount`, `hasDeferredChapterReady`,
/// `hasDeferredExternalTarget`, `isTransitioning`), and only the curl page-turn
/// style was wired to all of them — slide got none of the protection and every one
/// of the hazards. One owner, every style.
struct ReaderStackWriteGate {
    /// UIKit gesture-driven transitions in flight (`willTransitionTo` →
    /// `didFinishAnimating`). Counted, because the page curl starts a second turn while
    /// the first is still animating to its end: the reader touches the page again and
    /// UIKit sends will, will, did, did. As a flag, the first `didFinishAnimating` opened
    /// the gate under the second turn and the owed write landed inside a running curl
    /// (回饋中心 #282).
    private(set) var activeGestureCount = 0
    private var gestureStartTime: CFAbsoluteTime = 0
    /// A gesture began on top of the animation now running and is still in flight: the
    /// reader touched the page again before a tapped turn had landed. Asked of the running
    /// animation only, so a gesture whose end was lost earlier never holds up a later tap.
    private(set) var gestureOverlapsTransition = false
    /// An animation we started is in flight. Nested because a queued burst can hand
    /// off from one transition straight into the next.
    private(set) var activeTransitionCount = 0
    private var pendingWrites: [ReaderStackWrite] = []
    private var transitionStartTime: CFAbsoluteTime = 0

    /// A dropped UIKit completion would otherwise leak `activeTransitionCount` and
    /// block every later stack write forever — chapter layouts would land but never
    /// reach the screen. Real transitions finish well inside this budget, so a count
    /// still standing after it is a leak, cleared at the next `beginTransition`.
    private static let watchdogTimeout: CFAbsoluteTime = 2.5

    /// The one pan recognizer drives one turn at a time, so a turn that began this long
    /// ago and is still counted when the next begins has let go of the finger and had
    /// its settling animation; what is left of it is a `didFinishAnimating` UIKit never
    /// sent. Cleared at the next `beginGesture`, as the transition count is.
    private static let gestureOverlapWindow: CFAbsoluteTime = 2.5

    var isGestureInProgress: Bool { activeGestureCount > 0 }

    /// True while UIKit or an animation owns the page stack.
    var isBusy: Bool { isGestureInProgress || activeTransitionCount > 0 }

    var isAnimatingTransition: Bool { activeTransitionCount > 0 }

    var hasPendingWrites: Bool { !pendingWrites.isEmpty }

    // MARK: - Ownership windows

    mutating func beginGesture(at now: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()) {
        if activeGestureCount > 0, now - gestureStartTime >= Self.gestureOverlapWindow {
            AppLogger.render("⟐ stackWrite watchdog: resetting leaked gesture count=\(activeGestureCount)")
            activeGestureCount = 0
        }
        activeGestureCount += 1
        gestureStartTime = now
        if activeTransitionCount > 0 { gestureOverlapsTransition = true }
    }

    mutating func endGesture() {
        guard activeGestureCount > 0 else { return }
        activeGestureCount -= 1
        if activeGestureCount == 0 { gestureOverlapsTransition = false }
    }

    mutating func beginTransition() {
        resetTransitionCountIfStale()
        gestureOverlapsTransition = false
        activeTransitionCount += 1
        transitionStartTime = CFAbsoluteTimeGetCurrent()
    }

    mutating func endTransition() {
        guard activeTransitionCount > 0 else { return }
        activeTransitionCount -= 1
        if activeTransitionCount == 0 {
            transitionStartTime = 0
        }
    }

    private mutating func resetTransitionCountIfStale() {
        guard activeTransitionCount > 0,
              CFAbsoluteTimeGetCurrent() - transitionStartTime >= Self.watchdogTimeout
        else { return }
        AppLogger.render("⟐ stackWrite watchdog: resetting leaked transition count=\(activeTransitionCount)")
        activeTransitionCount = 0
    }

    // MARK: - Writes

    /// Records the intent and answers whether the caller may write the stack now.
    /// A `.deferred` write is replayed by `drain()` once the stack is free.
    mutating func request(_ write: ReaderStackWrite) -> ReaderStackWriteDecision {
        guard isBusy else { return .performNow }
        record(write)
        // `notice`, not `trace`: a deferred write is a chapter layout, a link, or a
        // destination that has *not* reached the screen yet. It is owed work, and when
        // the replay does not happen it is one of the ways the reader ends up looking
        // at a page nobody asked for.
        AppLogger.render(
            "⟐ stackWrite deferred \(write) gesture=\(isGestureInProgress) transitions=\(activeTransitionCount)",
            level: .notice
        )
        return .deferred
    }

    /// The single owed write, or nil. At most one write is ever returned per drain:
    /// running two `setViewControllers` calls back to back is the hazard this type
    /// exists to prevent.
    ///
    /// When several kinds are owed the highest-priority one wins rather than the
    /// newest, so the outcome does not depend on callback ordering. `visibleRefresh`
    /// outranks everything: until it is acknowledged the host re-delivers it on every
    /// update pass, so anything placed ahead of it would be overwritten by the late
    /// refresh, and the update pass its acknowledgement triggers re-delivers a pending
    /// external target. Next comes `externalTarget`, the only other write carrying a
    /// destination the user asked for; `chapterReady` and `appearance` merely re-place
    /// the position already showing, and resolve *through* a pending external target
    /// anyway, so dropping them loses nothing.
    mutating func drain() -> ReaderStackWrite? {
        guard !isBusy else { return nil }
        guard !pendingWrites.isEmpty else { return nil }
        let winner = pendingWrites.max(by: { $0.priority < $1.priority })
        // Everything else owed is dropped here. Deliberate (see above), but it used to
        // be invisible, and "the layout landed yet the page never changed" is exactly
        // the shape of one of the reader's standing bugs — so say which write lost.
        let dropped = pendingWrites.filter { $0.priority != winner?.priority }
        if !dropped.isEmpty, let winner {
            AppLogger.render(
                "⟐ stackWrite dropped \(dropped) inFavourOf=\(winner)",
                level: .notice
            )
        }
        pendingWrites.removeAll()
        return winner
    }

    mutating func cancelPendingWrites() {
        pendingWrites.removeAll()
    }

    mutating func reset() {
        activeGestureCount = 0
        gestureStartTime = 0
        gestureOverlapsTransition = false
        activeTransitionCount = 0
        transitionStartTime = 0
        pendingWrites.removeAll()
    }

    private mutating func record(_ write: ReaderStackWrite) {
        // One slot per kind: a second chapter-ready owes no more work than the first.
        // A link keeps its newest page, matching "latest intent wins" within the kind.
        // `chapterReady` and `appearance` share a slot because they replay the same way.
        pendingWrites.removeAll { $0.priority == write.priority }
        pendingWrites.append(write)
    }
}

private extension ReaderStackWrite {
    var priority: Int {
        switch self {
        case .chapterReady, .appearance: return 0
        case .link: return 1
        case .externalTarget: return 2
        case .visibleRefresh: return 3
        }
    }
}
