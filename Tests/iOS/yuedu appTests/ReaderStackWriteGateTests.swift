import Testing
@testable import yuedu_app

@Suite("ReaderStackWriteGate")
struct ReaderStackWriteGateTests {

    @Test func idleGateWritesImmediately() {
        var gate = ReaderStackWriteGate()
        #expect(!gate.isBusy)
        #expect(gate.request(.chapterReady) == .performNow)
        #expect(!gate.hasPendingWrites)
        #expect(gate.drain() == nil)
    }

    @Test func gestureDefersEveryWrite() {
        var gate = ReaderStackWriteGate()
        gate.beginGesture()

        #expect(gate.request(.chapterReady) == .deferred)
        #expect(gate.request(.externalTarget) == .deferred)
        #expect(gate.request(.link(page: 7)) == .deferred)
        // Still owned by UIKit — nothing may be replayed yet.
        #expect(gate.drain() == nil)

        gate.endGesture()
        #expect(gate.drain() == .externalTarget)
    }

    @Test func animatedTransitionDefersWrites() {
        var gate = ReaderStackWriteGate()
        gate.beginTransition()
        #expect(gate.isBusy)
        #expect(gate.request(.chapterReady) == .deferred)

        gate.endTransition()
        #expect(!gate.isBusy)
        #expect(gate.drain() == .chapterReady)
    }

    /// A queued page-turn burst hands off from one transition straight into the
    /// next. The gate must stay closed across the whole burst, not reopen between
    /// the hand-offs.
    @Test func nestedTransitionsKeepTheGateClosedUntilTheLastOneFinishes() {
        var gate = ReaderStackWriteGate()
        gate.beginTransition()
        gate.beginTransition()
        #expect(gate.request(.chapterReady) == .deferred)

        gate.endTransition()
        #expect(gate.isBusy)
        #expect(gate.drain() == nil)

        gate.endTransition()
        #expect(!gate.isBusy)
        #expect(gate.drain() == .chapterReady)
    }

    /// 回饋中心 #282: 仿真 starts a second turn while the first is still animating to its
    /// end, so UIKit sends will, will, did, did. The first `did` must not open the stack.
    @Test func overlappingGesturesKeepTheGateClosedUntilTheLastOneFinishes() {
        var gate = ReaderStackWriteGate()
        gate.beginGesture(at: 100)
        gate.beginGesture(at: 100.4)
        #expect(gate.request(.chapterReady) == .deferred)

        gate.endGesture()
        #expect(gate.isBusy)
        #expect(gate.drain() == nil)

        gate.endGesture()
        #expect(!gate.isBusy)
        #expect(gate.drain() == .chapterReady)
    }

    /// 回饋中心 #282: a touch that starts a native turn while a tapped one is playing owns
    /// the stack until it ends. One left over from before the tap says nothing about it.
    @Test func onlyAGestureBegunDuringTheAnimationOverlapsIt() {
        var gate = ReaderStackWriteGate()
        gate.beginTransition()
        #expect(!gate.gestureOverlapsTransition)
        gate.beginGesture()
        #expect(gate.gestureOverlapsTransition)
        gate.endTransition()
        #expect(gate.gestureOverlapsTransition)
        gate.endGesture()
        #expect(!gate.gestureOverlapsTransition)

        gate.beginGesture()  // its end is lost
        gate.beginTransition()
        #expect(!gate.gestureOverlapsTransition)
    }

    /// A `didFinishAnimating` UIKit never sent must not hold every later write: the next
    /// gesture, begun long after the lost one could still be settling, starts the count over.
    @Test func gestureWhoseEndNeverCameIsForgottenByTheNextOne() {
        var gate = ReaderStackWriteGate()
        gate.beginGesture(at: 100)
        gate.beginGesture(at: 110)
        _ = gate.request(.chapterReady)

        gate.endGesture()
        #expect(!gate.isBusy)
        #expect(gate.drain() == .chapterReady)
    }

    @Test func unbalancedEndGestureDoesNotUnderflow() {
        var gate = ReaderStackWriteGate()
        gate.endGesture()
        gate.beginGesture()
        #expect(gate.isBusy)
        gate.endGesture()
        #expect(!gate.isBusy)
    }

    @Test func gestureAndTransitionMustBothClearBeforeADrain() {
        var gate = ReaderStackWriteGate()
        gate.beginGesture()
        gate.beginTransition()
        #expect(gate.request(.chapterReady) == .deferred)

        gate.endGesture()
        #expect(gate.drain() == nil, "an animation still owns the stack")

        gate.endTransition()
        #expect(gate.drain() == .chapterReady)
    }

    /// At most one write per drain: two back-to-back `setViewControllers` calls are
    /// exactly the hazard this type exists to prevent.
    @Test func drainYieldsAtMostOneWriteAndClearsTheRest() {
        var gate = ReaderStackWriteGate()
        gate.beginGesture()
        _ = gate.request(.chapterReady)
        _ = gate.request(.externalTarget)
        gate.endGesture()

        #expect(gate.drain() == .externalTarget)
        #expect(gate.drain() == nil)
        #expect(!gate.hasPendingWrites)
    }

    /// Priority, not arrival order — so the outcome can't depend on which UIKit
    /// callback happened to fire first.
    @Test func externalTargetOutranksChapterReadyRegardlessOfOrder() {
        var first = ReaderStackWriteGate()
        first.beginGesture()
        _ = first.request(.externalTarget)
        _ = first.request(.chapterReady)
        first.endGesture()
        #expect(first.drain() == .externalTarget)

        var second = ReaderStackWriteGate()
        second.beginGesture()
        _ = second.request(.chapterReady)
        _ = second.request(.externalTarget)
        second.endGesture()
        #expect(second.drain() == .externalTarget)
    }

    /// The host re-delivers an unacknowledged refresh on every update pass, so a write
    /// placed ahead of it would be overwritten; its acknowledgement re-delivers the target.
    @Test func visibleRefreshOutranksEveryOtherWrite() {
        var gate = ReaderStackWriteGate()
        gate.beginGesture()
        _ = gate.request(.visibleRefresh)
        _ = gate.request(.externalTarget)
        _ = gate.request(.link(page: 2))
        gate.endGesture()
        #expect(gate.drain() == .visibleRefresh)
        #expect(gate.drain() == nil)
    }

    /// A theme change and a chapter landing re-place the same position the same way.
    @Test func appearanceAndChapterReadyShareOneSlot() {
        var gate = ReaderStackWriteGate()
        gate.beginGesture()
        _ = gate.request(.chapterReady)
        _ = gate.request(.appearance)
        gate.endGesture()
        #expect(gate.drain() == .appearance)
        #expect(gate.drain() == nil)
    }

    @Test func repeatedWritesOfOneKindCollapseToTheNewest() {
        var gate = ReaderStackWriteGate()
        gate.beginGesture()
        _ = gate.request(.link(page: 3))
        _ = gate.request(.link(page: 9))
        gate.endGesture()

        #expect(gate.drain() == .link(page: 9))
        #expect(gate.drain() == nil)
    }

    @Test func unbalancedEndTransitionDoesNotUnderflow() {
        var gate = ReaderStackWriteGate()
        gate.endTransition()
        gate.endTransition()
        #expect(!gate.isBusy)
        #expect(gate.request(.chapterReady) == .performNow)
    }

    @Test func resetClearsOwnershipAndPendingWrites() {
        var gate = ReaderStackWriteGate()
        gate.beginGesture()
        gate.beginTransition()
        _ = gate.request(.externalTarget)

        gate.reset()

        #expect(!gate.isBusy)
        #expect(!gate.hasPendingWrites)
        #expect(gate.drain() == nil)
    }

    @Test func cancelPendingWritesKeepsOwnershipButDropsTheBacklog() {
        var gate = ReaderStackWriteGate()
        gate.beginGesture()
        _ = gate.request(.chapterReady)
        gate.cancelPendingWrites()
        gate.endGesture()

        #expect(gate.drain() == nil)
    }
}
