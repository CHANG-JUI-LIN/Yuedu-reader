import Combine
import CoreGraphics
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import yuedu_app

@Suite("Reader render refresh", .serialized)
@MainActor
struct ReaderRenderRefreshTests {
    @Test("refresh requests preserve their rendering contract")
    func requestPreservesRenderingContract() {
        let position = CoreTextReadingPosition(spineIndex: 3, charOffset: 144)
        let request = ReaderRenderRefreshRequest(
            intent: .layout,
            mode: .scroll,
            settings: Self.makeSettings(fontSize: 18),
            position: position,
            viewportSize: CGSize(width: 390, height: 844)
        )

        #expect(request.mode == .scroll)
        #expect(request.position == position)
        #expect(request.intent == .layout)
    }

    @Test("only completed refresh results report completion")
    func onlyCompletedResultsReportCompletion() {
        #expect(ReaderRenderRefreshResult.completed(transactionID: 4).isCompleted)
        #expect(!ReaderRenderRefreshResult.superseded(transactionID: 5).isCompleted)
        #expect(
            !ReaderRenderRefreshResult.failed(
                transactionID: 6,
                failure: .engineUnavailable(.paged)
            ).isCompleted
        )
    }

    @Test("render settings classify layout and appearance changes")
    func renderSettingsClassifyRefreshIntent() {
        let base = Self.makeSettings(fontSize: 18)
        let layout = Self.makeSettings(fontSize: 20)
        let appearance = Self.makeSettings(
            fontSize: 18,
            theme: "night",
            textColor: .white,
            backgroundColor: .black
        )

        #expect(layout.refreshIntent(comparedTo: base) == .layout)
        #expect(appearance.refreshIntent(comparedTo: base) == .appearance)
        #expect(base.refreshIntent(comparedTo: base) == nil)
    }

    @Test("newer layout refresh supersedes older transaction")
    func newerRefreshSupersedesOlderTransaction() async {
        let renderer = EPUBPageRenderer()
        renderer.loadTXT(
            attributedBuilder: MutableReaderRefreshBuilder(body: "Body"),
            bookIdentifier: UUID().uuidString,
            renderSize: CGSize(width: 320, height: 480),
            settings: Self.makeSettings(fontSize: 18)
        )
        await waitUntilPagedReady(renderer)

        let first = Task {
            await renderer.refresh(Self.request(fontSize: 19))
        }
        let firstCommit = await waitForVisibleCommit(renderer)
        let second = Task {
            await renderer.refresh(Self.request(fontSize: 22))
        }
        let secondCommit = await waitForVisibleCommit(
            renderer,
            after: firstCommit.transactionID
        )
        renderer.finishVisibleRefresh(
            transactionID: secondCommit.transactionID,
            outcome: .applied
        )

        #expect(await first.value == .superseded(transactionID: 1))
        #expect(await second.value == .completed(transactionID: 2))
        #expect((renderer.engine as? CoreTextPageEngine)?.renderSettings.fontSize == 22)
        #expect(renderer.scrollEngine?.renderSettings.fontSize == 22)
    }

    @Test("chapter refresh invalidates shared document once")
    func chapterRefreshInvalidatesSharedDocumentOnce() async {
        let builder = MutableReaderRefreshBuilder(body: "Body")
        let renderer = EPUBPageRenderer()
        renderer.loadTXT(
            attributedBuilder: builder,
            bookIdentifier: UUID().uuidString,
            renderSize: CGSize(width: 320, height: 480),
            settings: Self.makeSettings(fontSize: 18)
        )
        await waitUntilPagedReady(renderer)
        #expect(builder.buildCount == 1)

        // Match ReaderView.submitChapterContentRefresh: content supply is
        // outside the latest-wins visible refresh transaction, so a later
        // chapter notification cannot cancel this chapter's rebuild.
        builder.body = "Updated body"
        await renderer.engine?.notifyChapterDataChanged(at: 0)
        #expect(builder.buildCount == 2)
        #expect(renderer.engine?.chapterText(forSpine: 0) == "Updated body")

        let task = Task {
            await renderer.refresh(
                ReaderRenderRefreshRequest(
                    intent: .chapterContent(0),
                    mode: .paged,
                    settings: Self.makeSettings(fontSize: 18),
                    position: .chapterStart(0),
                    viewportSize: CGSize(width: 320, height: 480)
                )
            )
        }
        let commit = await waitForVisibleCommit(renderer)
        renderer.finishVisibleRefresh(
            transactionID: commit.transactionID,
            outcome: .applied
        )

        #expect(await task.value == .completed(transactionID: 1))
        #expect(builder.buildCount == 2)
        #expect(renderer.engine?.chapterText(forSpine: 0) == "Updated body")
    }

    @Test("newer layout refresh rebuilds target while older prepare is in flight")
    func newerRefreshRebuildsTargetDuringOlderPrepare() async {
        let builder = MutableReaderRefreshBuilder(body: "Body")
        let renderer = EPUBPageRenderer()
        renderer.loadTXT(
            attributedBuilder: builder,
            bookIdentifier: UUID().uuidString,
            renderSize: CGSize(width: 320, height: 480),
            settings: Self.makeSettings(fontSize: 18)
        )
        await waitUntilPagedReady(renderer)
        let engine = renderer.engine as? CoreTextPageEngine
        let callbackProbe = ReaderRefreshCallbackProbe()
        engine?.onChapterReady = { _ in callbackProbe.chapterReadyCount += 1 }
        engine?.onNavigateToPage = { _ in callbackProbe.navigateCount += 1 }

        builder.gateBuild(fontSize: 19)
        let firstResultProbe = ReaderRefreshResultProbe()
        let first = Task {
            let result = await renderer.refresh(Self.request(fontSize: 19))
            firstResultProbe.result = result
            return result
        }
        await builder.waitUntilGatedBuildStarts()
        #expect(renderer.pendingVisibleRefreshCommit == nil)

        let second = Task {
            await renderer.refresh(Self.request(fontSize: 22))
        }
        await builder.waitUntilBuildStarts(fontSize: 22)
        await Task.yield()
        #expect(renderer.activeRefreshPreparationCount == 1)

        let firstReturnedBeforeGateRelease = firstResultProbe.result != nil
        #expect(firstResultProbe.result == .superseded(transactionID: 1))
        #expect(builder.hasPendingGatedBuild)
        if !firstReturnedBeforeGateRelease {
            builder.releaseGatedBuild()
        }

        let firstResult = await first.value
        let secondCommit = await waitForVisibleCommit(renderer)
        renderer.finishVisibleRefresh(
            transactionID: secondCommit.transactionID,
            outcome: .applied
        )
        let secondResult = await second.value
        #expect(renderer.activeRefreshPreparationCount == 0)
        let readyCountAfterSecond = callbackProbe.chapterReadyCount
        let navigateCountAfterSecond = callbackProbe.navigateCount
        let pageAfterSecond = engine?.currentPage
        let wasRelayingAfterSecond = engine?.isRelaying
        let completionCountAfterSecond =
            renderer.refreshPreparationCompletionCount

        if builder.hasPendingGatedBuild {
            builder.releaseGatedBuild()
        }
        await builder.waitUntilGatedBuildReturns()
        while renderer.refreshPreparationCompletionCount
                == completionCountAfterSecond {
            await Task.yield()
        }

        #expect(firstResult == .superseded(transactionID: 1))
        #expect(secondResult == .completed(transactionID: 2))
        #expect(secondCommit.transactionID == 2)
        #expect(engine?.layouts[0] != nil)
        #expect(engine?.renderSettings.fontSize == 22)
        #expect(callbackProbe.chapterReadyCount == readyCountAfterSecond)
        #expect(callbackProbe.navigateCount == navigateCountAfterSecond)
        #expect(engine?.currentPage == pageAfterSecond)
        #expect(wasRelayingAfterSecond == false)
        #expect(engine?.isRelaying == false)
        #expect(
            renderer.refreshPreparationCompletionCount
                == completionCountAfterSecond + 1
        )
    }

    @Test("paged appearance does not mark stale content revision applied")
    func pagedAppearancePreservesStaleContentRevision() async {
        let builder = MutableReaderRefreshBuilder(body: "Old body")
        let renderer = EPUBPageRenderer()
        renderer.loadTXT(
            attributedBuilder: builder,
            bookIdentifier: UUID().uuidString,
            renderSize: CGSize(width: 320, height: 480),
            settings: Self.makeSettings(fontSize: 18)
        )
        await waitUntilPagedReady(renderer)
        builder.body = "New body"

        let scrollContent = Task {
            await renderer.refresh(
                Self.request(
                    intent: .chapterContent(0),
                    mode: .scroll,
                    fontSize: 18
                )
            )
        }
        let scrollCommit = await waitForVisibleCommit(renderer)
        _ = await renderer.scrollEngine?.reslice(
            restoreAt: 0,
            contentWidth: 288,
            restorePosition: .chapterStart(0)
        )
        renderer.finishVisibleRefresh(
            transactionID: scrollCommit.transactionID,
            outcome: .applied
        )
        #expect(await scrollContent.value == .completed(transactionID: 1))

        let appearance = Task {
            await renderer.refresh(
                Self.request(
                    intent: .appearance,
                    mode: .paged,
                    fontSize: 18
                )
            )
        }
        let appearanceCommit = await waitForVisibleCommit(
            renderer,
            after: scrollCommit.transactionID
        )
        renderer.finishVisibleRefresh(
            transactionID: appearanceCommit.transactionID,
            outcome: .applied
        )
        #expect(await appearance.value == .completed(transactionID: 2))
        #expect(
            (renderer.engine as? CoreTextPageEngine)?
                .layouts[0]?.attributedString.string == "Old body"
        )

        let activation = Task {
            await renderer.refresh(
                Self.request(
                    intent: .modeActivation,
                    mode: .paged,
                    fontSize: 18
                )
            )
        }
        let activationCommit = await waitForVisibleCommit(
            renderer,
            after: appearanceCommit.transactionID
        )
        #expect(
            (renderer.engine as? CoreTextPageEngine)?
                .layouts[0]?.attributedString.string == "New body"
        )
        renderer.finishVisibleRefresh(
            transactionID: activationCommit.transactionID,
            outcome: .applied
        )
        #expect(await activation.value == .completed(transactionID: 3))
    }

    @Test("paged appearance does not consume stale layout revision")
    func pagedAppearancePreservesStaleLayoutRevision() async {
        let renderer = EPUBPageRenderer()
        renderer.loadTXT(
            attributedBuilder: MutableReaderRefreshBuilder(body: "Body"),
            bookIdentifier: UUID().uuidString,
            renderSize: CGSize(width: 320, height: 480),
            settings: Self.makeSettings(fontSize: 18)
        )
        await waitUntilPagedReady(renderer)
        #expect(Self.pagedLayoutFontSize(renderer) == 18)

        let scrollLayout = Task {
            await renderer.refresh(
                Self.request(
                    intent: .layout,
                    mode: .scroll,
                    fontSize: 22
                )
            )
        }
        let scrollLayoutCommit = await waitForVisibleCommit(renderer)
        _ = await renderer.scrollEngine?.reslice(
            restoreAt: 0,
            contentWidth: 288,
            restorePosition: .chapterStart(0)
        )
        renderer.finishVisibleRefresh(
            transactionID: scrollLayoutCommit.transactionID,
            outcome: .applied
        )
        #expect(await scrollLayout.value == .completed(transactionID: 1))

        let appearanceSettings = Self.makeSettings(
            fontSize: 22,
            theme: "night",
            textColor: .white,
            backgroundColor: .black
        )
        let appearance = Task {
            await renderer.refresh(
                Self.request(
                    intent: .appearance,
                    mode: .paged,
                    settings: appearanceSettings
                )
            )
        }
        let appearanceCommit = await waitForVisibleCommit(
            renderer,
            after: scrollLayoutCommit.transactionID
        )
        renderer.finishVisibleRefresh(
            transactionID: appearanceCommit.transactionID,
            outcome: .applied
        )
        #expect(await appearance.value == .completed(transactionID: 2))
        #expect(Self.pagedLayoutFontSize(renderer) == 18)

        let activation = Task {
            await renderer.refresh(
                Self.request(
                    intent: .modeActivation,
                    mode: .paged,
                    settings: appearanceSettings
                )
            )
        }
        let activationCommit = await waitForVisibleCommit(
            renderer,
            after: appearanceCommit.transactionID
        )
        #expect(Self.pagedLayoutFontSize(renderer) == 22)
        renderer.finishVisibleRefresh(
            transactionID: activationCommit.transactionID,
            outcome: .applied
        )
        #expect(await activation.value == .completed(transactionID: 3))
    }

    @Test("fresh scroll mode activation completes without visible commit")
    func freshScrollActivationCompletesImmediately() async {
        let renderer = EPUBPageRenderer()
        renderer.loadTXT(
            attributedBuilder: MutableReaderRefreshBuilder(body: "Body"),
            bookIdentifier: UUID().uuidString,
            renderSize: CGSize(width: 320, height: 480),
            settings: Self.makeSettings(fontSize: 18)
        )
        await waitUntilPagedReady(renderer)
        let request = Self.request(
            intent: .modeActivation,
            mode: .scroll,
            fontSize: 18
        )

        let first = Task { await renderer.refresh(request) }
        let firstCommit = await waitForVisibleCommit(renderer)
        _ = await renderer.scrollEngine?.reslice(
            restoreAt: 0,
            contentWidth: 288,
            restorePosition: .chapterStart(0)
        )
        renderer.finishVisibleRefresh(
            transactionID: firstCommit.transactionID,
            outcome: .applied
        )
        #expect(await first.value == .completed(transactionID: 1))

        let second = Task { await renderer.refresh(request) }
        let unexpectedCommitFinisher = Task<ReaderVisibleRefreshCommit?, Never> {
            @MainActor in
            while !Task.isCancelled {
                if let commit = renderer.pendingVisibleRefreshCommit,
                   commit.transactionID > firstCommit.transactionID {
                    renderer.finishVisibleRefresh(
                        transactionID: commit.transactionID,
                        outcome: .applied
                    )
                    return commit
                }
                await Task.yield()
            }
            return nil
        }
        let secondResult = await second.value
        unexpectedCommitFinisher.cancel()
        let unexpectedCommit = await unexpectedCommitFinisher.value

        #expect(secondResult == .completed(transactionID: 2))
        #expect(unexpectedCommit == nil)
        #expect(renderer.pendingVisibleRefreshCommit == nil)
    }

    @Test("a superseding refresh keeps an unacknowledged visible commit alive")
    func supersedingRefreshKeepsOutstandingVisibleCommit() async {
        let renderer = EPUBPageRenderer()
        renderer.loadTXT(
            attributedBuilder: MutableReaderRefreshBuilder(body: "Body"),
            bookIdentifier: UUID().uuidString,
            renderSize: CGSize(width: 320, height: 480),
            settings: Self.makeSettings(fontSize: 18)
        )
        await waitUntilPagedReady(renderer)

        let activation = Task {
            await renderer.refresh(
                Self.request(
                    intent: .modeActivation,
                    mode: .scroll,
                    fontSize: 18
                )
            )
        }
        let commit = await waitForVisibleCommit(renderer)

        // The host has not acknowledged `commit` yet, and the commit is the only thing
        // that makes the scroll collection reslice. Changing an online chapter always
        // lands a second refresh at exactly this point — the `.ready` transition also
        // prefetches the adjacent chapters, and each of those completions submits its
        // own refresh — so dropping the commit here left the chapter blank forever.
        let follower = Task {
            await renderer.refresh(
                Self.request(
                    intent: .chapterContent(1),
                    mode: .scroll,
                    fontSize: 18
                )
            )
        }
        #expect(await activation.value == .superseded(transactionID: 1))
        #expect(await follower.value == .completed(transactionID: 2))
        #expect(
            renderer.pendingVisibleRefreshCommit?.transactionID
                == commit.transactionID
        )

        // The superseded transaction answered its caller already; acknowledging its
        // commit must still clear the channel without resuming that caller twice.
        renderer.finishVisibleRefresh(
            transactionID: commit.transactionID,
            outcome: .applied
        )
        #expect(renderer.pendingVisibleRefreshCommit == nil)
    }

    @Test("paged host applies a visible refresh commit")
    func pagedHostAppliesVisibleRefreshCommit() async throws {
        let renderer = EPUBPageRenderer()
        renderer.loadTXT(
            attributedBuilder: MutableReaderRefreshBuilder(body: "Paged host body"),
            bookIdentifier: UUID().uuidString,
            renderSize: CGSize(width: 320, height: 480),
            settings: Self.makeSettings(fontSize: 18)
        )
        await waitUntilPagedReady(renderer)
        let engine = try #require(renderer.engine)
        var currentPage = 0
        let binding = Binding<Int>(
            get: { currentPage },
            set: { currentPage = $0 }
        )
        let coordinator = CoreTextPageEngineView.Coordinator(
            engine: engine,
            pageTurnStyle: .slide,
            theme: .white,
            playbackHighlight: nil,
            isRTL: false,
            isDoublePageSpread: false,
            spreadGutter: 0,
            sessionCoordinator: nil,
            externalTargetPosition: nil,
            clearExternalTargetPosition: {},
            currentPage: binding,
            onPageChanged: { _, _ in },
            onTapZone: { _ in },
            onSwipeUpExit: {}
        )
        let pageViewController = UIPageViewController(
            transitionStyle: .scroll,
            navigationOrientation: .horizontal
        )
        pageViewController.view.frame = CGRect(x: 0, y: 0, width: 320, height: 480)
        pageViewController.setViewControllers(
            [engine.pageViewController(at: 0)],
            direction: .forward,
            animated: false
        )

        var appliedTransactionIDs: [UInt64] = []
        coordinator.applyVisibleRefresh(
            ReaderVisibleRefreshCommit(
                transactionID: 7,
                mode: .paged,
                position: CoreTextReadingPosition(spineIndex: 0, charOffset: 20)
            ),
            on: pageViewController
        ) { transactionID, outcome in
            if outcome == .applied {
                appliedTransactionIDs.append(transactionID)
            }
        }

        #expect(coordinator.lastAppliedRefreshTransactionID == 7)
        #expect(appliedTransactionIDs == [7])
        #expect(
            (pageViewController.viewControllers?.first as? any PageIndexProviding)?.globalPageIndex
                == engine.pageIndex(
                    for: CoreTextReadingPosition(spineIndex: 0, charOffset: 20)
                )
        )
        #expect(
            (pageViewController.viewControllers?.first as? CoreTextReadingPositionProviding)?
                .coreTextReadingPosition
                == engine.readingPosition(
                    forPage: engine.pageIndex(
                        for: CoreTextReadingPosition(spineIndex: 0, charOffset: 20)
                    ) ?? 0
                )
        )
    }

    /// Crashlytics 86f0a957: "No view controller managing visible view". A refresh that
    /// lands mid-swipe (a setting synced from iCloud) rewrote the page stack under UIKit's
    /// scroll. It now waits for the swipe and is applied once the stack is free.
    @Test("paged host holds a visible refresh until the swipe ends")
    func pagedHostHoldsVisibleRefreshDuringSwipe() async throws {
        let renderer = EPUBPageRenderer()
        renderer.loadTXT(
            attributedBuilder: MutableReaderRefreshBuilder(body: "Paged host body"),
            bookIdentifier: UUID().uuidString,
            renderSize: CGSize(width: 320, height: 480),
            settings: Self.makeSettings(fontSize: 18)
        )
        await waitUntilPagedReady(renderer)
        let engine = try #require(renderer.engine)
        let coordinator = CoreTextPageEngineView.Coordinator(
            engine: engine,
            pageTurnStyle: .slide,
            theme: .white,
            playbackHighlight: nil,
            isRTL: false,
            isDoublePageSpread: false,
            spreadGutter: 0,
            sessionCoordinator: nil,
            externalTargetPosition: nil,
            clearExternalTargetPosition: {},
            currentPage: .constant(0),
            onPageChanged: { _, _ in },
            onTapZone: { _ in },
            onSwipeUpExit: {}
        )
        let pageViewController = UIPageViewController(
            transitionStyle: .scroll,
            navigationOrientation: .horizontal
        )
        pageViewController.view.frame = CGRect(x: 0, y: 0, width: 320, height: 480)
        pageViewController.setViewControllers([engine.pageViewController(at: 0)], direction: .forward, animated: false)
        let showing = try #require(pageViewController.viewControllers?.first)

        coordinator.pageViewController(pageViewController, willTransitionTo: [UIViewController()])
        var applied: [UInt64] = []
        coordinator.applyVisibleRefresh(
            ReaderVisibleRefreshCommit(
                transactionID: 9,
                mode: .paged,
                position: CoreTextReadingPosition(spineIndex: 0, charOffset: 20)
            ),
            on: pageViewController
        ) { transactionID, outcome in
            if outcome == .applied { applied.append(transactionID) }
        }
        #expect(applied.isEmpty)
        #expect(pageViewController.viewControllers?.first === showing)

        coordinator.pageViewController(
            pageViewController,
            didFinishAnimating: true,
            previousViewControllers: [showing],
            transitionCompleted: false
        )
        try await waitUntil { !applied.isEmpty }
        #expect(applied == [9])
        #expect(coordinator.lastAppliedRefreshTransactionID == 9)
    }

    /// The waiting refresh carries the position from before the swipe; a swipe that
    /// turned the page must not be undone by it.
    @Test("a refresh held through a completed swipe keeps the page the swipe landed on")
    func heldRefreshKeepsLandedPage() async throws {
        let renderer = EPUBPageRenderer()
        renderer.loadTXT(
            attributedBuilder: MutableReaderRefreshBuilder(
                body: String(repeating: "Paged host body sentence. ", count: 400)
            ),
            bookIdentifier: UUID().uuidString,
            renderSize: CGSize(width: 320, height: 480),
            settings: Self.makeSettings(fontSize: 18)
        )
        await waitUntilPagedReady(renderer)
        let engine = try #require(renderer.engine)
        try #require(engine.totalPages > 2)
        let coordinator = CoreTextPageEngineView.Coordinator(
            engine: engine,
            pageTurnStyle: .slide,
            theme: .white,
            playbackHighlight: nil,
            isRTL: false,
            isDoublePageSpread: false,
            spreadGutter: 0,
            sessionCoordinator: nil,
            externalTargetPosition: nil,
            clearExternalTargetPosition: {},
            currentPage: .constant(0),
            onPageChanged: { _, _ in },
            onTapZone: { _ in },
            onSwipeUpExit: {}
        )
        let pageViewController = UIPageViewController(
            transitionStyle: .scroll,
            navigationOrientation: .horizontal
        )
        pageViewController.view.frame = CGRect(x: 0, y: 0, width: 320, height: 480)
        let showing = engine.pageViewController(at: 0)
        pageViewController.setViewControllers([showing], direction: .forward, animated: false)

        let landing = engine.pageViewController(at: 1)
        coordinator.pageViewController(pageViewController, willTransitionTo: [landing])
        var applied: [UInt64] = []
        coordinator.applyVisibleRefresh(
            ReaderVisibleRefreshCommit(
                transactionID: 4,
                mode: .paged,
                position: try #require(engine.readingPosition(forPage: 0))
            ),
            on: pageViewController
        ) { transactionID, outcome in
            if outcome == .applied { applied.append(transactionID) }
        }
        // UIKit's swipe lands on the next page.
        pageViewController.setViewControllers([landing], direction: .forward, animated: false)
        coordinator.pageViewController(
            pageViewController,
            didFinishAnimating: true,
            previousViewControllers: [showing],
            transitionCompleted: true
        )
        try await waitUntil { !applied.isEmpty }
        #expect(applied == [4])
        #expect((pageViewController.viewControllers?.first as? any PageIndexProviding)?.globalPageIndex == 1)
    }

    /// 回饋中心 #282: 仿真 lets the reader start a turn while the last one is still animating
    /// to its end, and UIKit reports will, will, did, did. The first `didFinishAnimating`
    /// used to open the stack to the owed write under the second turn, and to save the page
    /// that turn was heading for — which it then abandoned.
    @Test("a write held through overlapping turns waits for the last, and the position is the page left showing")
    func overlappingTurnsSettleOnTheLast() async throws {
        let renderer = EPUBPageRenderer()
        renderer.loadTXT(
            attributedBuilder: MutableReaderRefreshBuilder(
                body: String(repeating: "Paged host body sentence. ", count: 400)
            ),
            bookIdentifier: UUID().uuidString,
            renderSize: CGSize(width: 320, height: 480),
            settings: Self.makeSettings(fontSize: 18)
        )
        await waitUntilPagedReady(renderer)
        let engine = try #require(renderer.engine)
        try #require(engine.totalPages > 3)
        var reported: [CoreTextReadingPosition] = []
        let coordinator = CoreTextPageEngineView.Coordinator(
            engine: engine,
            pageTurnStyle: .curl,
            theme: .white,
            playbackHighlight: nil,
            isRTL: false,
            isDoublePageSpread: false,
            spreadGutter: 0,
            sessionCoordinator: nil,
            externalTargetPosition: nil,
            clearExternalTargetPosition: {},
            currentPage: .constant(2),
            onPageChanged: { _, position in if let position { reported.append(position) } },
            onTapZone: { _ in },
            onSwipeUpExit: {}
        )
        let pageViewController = UIPageViewController(
            transitionStyle: .pageCurl,
            navigationOrientation: .horizontal
        )
        pageViewController.view.frame = CGRect(x: 0, y: 0, width: 320, height: 480)
        let start = engine.pageViewController(at: 2)
        let firstLanding = engine.pageViewController(at: 1)
        let secondLanding = engine.pageViewController(at: 0)
        pageViewController.setViewControllers([start], direction: .forward, animated: false)

        // Two turns back, the second begun before the first has finished.
        coordinator.pageViewController(pageViewController, willTransitionTo: [firstLanding])
        coordinator.pageViewController(pageViewController, willTransitionTo: [secondLanding])
        var applied: [UInt64] = []
        coordinator.applyVisibleRefresh(
            ReaderVisibleRefreshCommit(
                transactionID: 5,
                mode: .paged,
                position: try #require(engine.readingPosition(forPage: 2))
            ),
            on: pageViewController
        ) { transactionID, outcome in
            if outcome == .applied { applied.append(transactionID) }
        }

        // The first turn finishes. UIKit's stack already names the second turn's page.
        pageViewController.setViewControllers([secondLanding], direction: .reverse, animated: false)
        coordinator.pageViewController(
            pageViewController,
            didFinishAnimating: true,
            previousViewControllers: [start],
            transitionCompleted: true
        )
        // A replay hops one main-queue turn; two have gone by here.
        for _ in 0..<2 {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
        #expect(applied.isEmpty)
        #expect(pageViewController.viewControllers?.first === secondLanding)
        #expect(reported.isEmpty)

        // The second turn is abandoned: UIKit puts back the page the first one reached.
        pageViewController.setViewControllers([firstLanding], direction: .forward, animated: false)
        coordinator.pageViewController(
            pageViewController,
            didFinishAnimating: true,
            previousViewControllers: [firstLanding],
            transitionCompleted: false
        )
        try await waitUntil { !applied.isEmpty }
        #expect(applied == [5])
        #expect((pageViewController.viewControllers?.first as? any PageIndexProviding)?.globalPageIndex == 1)
        #expect(reported.last == engine.readingPosition(forPage: 1))
    }

    /// The same crash through the theme: a theme synced from iCloud, or the reader's
    /// dark mode following the system, can change mid-swipe.
    @Test("paged host redraws a theme change only after the swipe ends")
    func pagedHostHoldsThemeChangeDuringSwipe() async throws {
        let renderer = EPUBPageRenderer()
        renderer.loadTXT(
            attributedBuilder: MutableReaderRefreshBuilder(body: "Paged host body"),
            bookIdentifier: UUID().uuidString,
            renderSize: CGSize(width: 320, height: 480),
            settings: Self.makeSettings(fontSize: 18)
        )
        await waitUntilPagedReady(renderer)
        let engine = try #require(renderer.engine)
        let state = PagedHostTheme()
        let host = UIHostingController(rootView: ThemedPagedHost(state: state, engine: engine))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 320, height: 480)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await waitUntil { host.firstDescendant(UIPageViewController.self)?.viewControllers?.first != nil }
        let pageViewController = try #require(host.firstDescendant(UIPageViewController.self))
        let coordinator = try #require(pageViewController.delegate as? CoreTextPageEngineView.Coordinator)
        let showing = try #require(pageViewController.viewControllers?.first)

        coordinator.pageViewController(pageViewController, willTransitionTo: [UIViewController()])
        state.theme = .night
        try await waitUntil { coordinator.currentTheme == .night }
        #expect(pageViewController.viewControllers?.first === showing)

        coordinator.pageViewController(
            pageViewController,
            didFinishAnimating: true,
            previousViewControllers: [showing],
            transitionCompleted: false
        )
        try await waitUntil { pageViewController.viewControllers?.first !== showing }
    }

    /// FB-131: backgrounded, the system turns the window to landscape for the app-switcher
    /// snapshot and straight back. Both reports arrive before the first refresh reaches the
    /// engine, so the engine still holds the portrait size when the second one is judged.
    @Test("a size reported back before the engine moves still gets laid out")
    func sizeReportedBackBeforeEngineMovesStillGetsLaidOut() {
        let portrait = CGSize(width: 466, height: 678)
        let landscape = CGSize(width: 951, height: 669)
        var submitted = ReaderSubmittedLayoutSize()

        #expect(submitted.needsLayout(toFit: landscape, engineRenderSize: portrait))
        submitted.record(Self.request(viewportSize: landscape))

        // The landscape refresh is still on its way: the engine has not moved.
        #expect(submitted.needsLayout(toFit: portrait, engineRenderSize: portrait))
        submitted.record(Self.request(viewportSize: portrait))
        #expect(!submitted.needsLayout(toFit: portrait, engineRenderSize: landscape))
    }

    @Test("only refreshes that lay out at the viewport move the submitted size")
    func onlyLayoutRefreshesMoveTheSubmittedSize() {
        var submitted = ReaderSubmittedLayoutSize()
        let size = CGSize(width: 466, height: 678)
        submitted.record(Self.request(intent: .appearance, viewportSize: size))
        submitted.record(Self.request(intent: .chapterContent(0), viewportSize: size))
        submitted.record(Self.request(intent: .modeActivation, viewportSize: size))
        submitted.record(Self.request(intent: .layout, viewportSize: .zero))
        #expect(submitted.size == nil)
        submitted.record(Self.request(intent: .documentStyle, viewportSize: size))
        #expect(submitted.size == size)
    }

    @Test("a snapshot size laid out and taken back leaves the page count it started with")
    func snapshotSizeTakenBackRestoresPageCount() async {
        let portrait = CGSize(width: 320, height: 480)
        let landscape = CGSize(width: 480, height: 320)
        let renderer = EPUBPageRenderer()
        renderer.loadTXT(
            attributedBuilder: MutableReaderRefreshBuilder(
                body: String(repeating: "閱讀直排的一段正文，用來排出好幾頁。\n", count: 120)
            ),
            bookIdentifier: UUID().uuidString,
            renderSize: portrait,
            settings: Self.makeSettings(fontSize: 18)
        )
        await waitUntilPagedReady(renderer)
        let engine = renderer.engine as? CoreTextPageEngine
        let portraitPages = engine?.totalPages ?? 0
        #expect(portraitPages > 1)

        let away = Task { await renderer.refresh(Self.request(viewportSize: landscape)) }
        let back = Task { await renderer.refresh(Self.request(viewportSize: portrait)) }
        let commit = await waitForVisibleCommit(renderer, after: 1)
        renderer.finishVisibleRefresh(transactionID: commit.transactionID, outcome: .applied)

        #expect(await away.value == .superseded(transactionID: 1))
        #expect(await back.value == .completed(transactionID: 2))
        #expect(engine?.renderSize == portrait)
        #expect(engine?.layouts[0]?.renderSize == portrait)
        #expect(engine?.totalPages == portraitPages)
    }

    private static func request(
        intent: ReaderRenderRefreshIntent = .layout,
        viewportSize: CGSize
    ) -> ReaderRenderRefreshRequest {
        ReaderRenderRefreshRequest(
            intent: intent,
            mode: .paged,
            settings: makeSettings(fontSize: 18),
            position: .chapterStart(0),
            viewportSize: viewportSize
        )
    }

    private static func makeSettings(
        fontSize: CGFloat,
        theme: String = "sepia",
        textColor: UIColor = .black,
        backgroundColor: UIColor = .white
    ) -> ReaderRenderSettings {
        ReaderRenderSettings(
            theme: theme,
            textColor: textColor,
            backgroundColor: backgroundColor,
            fontSize: fontSize,
            lineHeightMultiple: 1.6,
            lineSpacing: 10,
            paragraphSpacing: 8,
            letterSpacing: 0,
            marginH: 24,
            marginV: 16,
            footerHeight: 24,
            contentInsets: .zero
        )
    }

    private static func request(fontSize: CGFloat) -> ReaderRenderRefreshRequest {
        request(intent: .layout, mode: .paged, fontSize: fontSize)
    }

    private static func request(
        intent: ReaderRenderRefreshIntent,
        mode: ReaderDisplayMode,
        fontSize: CGFloat
    ) -> ReaderRenderRefreshRequest {
        request(
            intent: intent,
            mode: mode,
            settings: makeSettings(fontSize: fontSize)
        )
    }

    private static func request(
        intent: ReaderRenderRefreshIntent,
        mode: ReaderDisplayMode,
        settings: ReaderRenderSettings
    ) -> ReaderRenderRefreshRequest {
        ReaderRenderRefreshRequest(
            intent: intent,
            mode: mode,
            settings: settings,
            position: .chapterStart(0),
            viewportSize: CGSize(width: 320, height: 480)
        )
    }

    private static func pagedLayoutFontSize(
        _ renderer: EPUBPageRenderer
    ) -> CGFloat? {
        guard let attributedString = (renderer.engine as? CoreTextPageEngine)?
            .layouts[0]?.attributedString,
              attributedString.length > 0
        else { return nil }
        return (attributedString.attribute(
            .font,
            at: 0,
            effectiveRange: nil
        ) as? UIFont)?.pointSize
    }
}

@MainActor
private final class MutableReaderRefreshBuilder: @preconcurrency AttributedStringBuilding {
    let chapterCount = 1
    var body: String
    private(set) var buildCount = 0
    private var gatedFontSize: CGFloat?
    private var gatedBuildStarted = false
    private var gatedBuildReturned = false
    private var gatedBuildContinuation: CheckedContinuation<Void, Never>?
    private var startedFontSizes: Set<CGFloat> = []

    var hasPendingGatedBuild: Bool {
        gatedBuildContinuation != nil
    }

    init(body: String) {
        self.body = body
    }

    func chapterTitle(at index: Int) -> String {
        "Chapter \(index)"
    }

    func chapterDataSize(at index: Int) async -> Int {
        body.utf8.count
    }

    func gateBuild(fontSize: CGFloat) {
        gatedFontSize = fontSize
        gatedBuildStarted = false
        gatedBuildReturned = false
    }

    func waitUntilGatedBuildStarts() async {
        while !gatedBuildStarted {
            await Task.yield()
        }
    }

    func waitUntilBuildStarts(fontSize: CGFloat) async {
        while !startedFontSizes.contains(fontSize) {
            await Task.yield()
        }
    }

    func waitUntilGatedBuildReturns() async {
        while !gatedBuildReturned {
            await Task.yield()
        }
    }

    func releaseGatedBuild() {
        gatedBuildContinuation?.resume()
        gatedBuildContinuation = nil
        gatedFontSize = nil
    }

    func buildChapter(
        at index: Int,
        settings: ReaderRenderSettings,
        themeTextColor: UIColor,
        themeBackgroundColor: UIColor
    ) async throws -> AttributedChapterBuildResult {
        buildCount += 1
        startedFontSizes.insert(settings.fontSize)
        if settings.fontSize == gatedFontSize {
            gatedBuildStarted = true
            await withCheckedContinuation { continuation in
                gatedBuildContinuation = continuation
            }
            gatedBuildReturned = true
        }
        return AttributedChapterBuildResult(
            attributedString: NSAttributedString(
                string: body,
                attributes: [
                    .font: UIFont.systemFont(ofSize: settings.fontSize),
                    .foregroundColor: themeTextColor,
                ]
            ),
            imagePage: nil,
            pageBackgroundImage: nil,
            anchorOffsets: [:]
        )
    }
}

@MainActor
private final class ReaderRefreshResultProbe {
    var result: ReaderRenderRefreshResult?
}

@MainActor
private final class ReaderRefreshCallbackProbe {
    var chapterReadyCount = 0
    var navigateCount = 0
}

@MainActor
private func waitForVisibleCommit(
    _ renderer: EPUBPageRenderer,
    after transactionID: UInt64 = 0
) async -> ReaderVisibleRefreshCommit {
    while true {
        if let commit = renderer.pendingVisibleRefreshCommit,
           commit.transactionID > transactionID {
            return commit
        }
        await Task.yield()
    }
}

@MainActor
private func waitUntilPagedReady(_ renderer: EPUBPageRenderer) async {
    while !renderer.isCoreTextReady {
        await Task.yield()
    }
}

/// Polls `condition` while the main queue runs (stack-write replays hop a runloop turn).
@MainActor
private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        guard Date() < deadline else {
            Issue.record("Timed out waiting for the paged host")
            return
        }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
}

@MainActor
private final class PagedHostTheme: ObservableObject {
    @Published var theme: ReaderTheme = .white
}

/// The paged reader as SwiftUI hosts it, so a theme change reaches
/// `updateUIViewController` the way it does in the app.
private struct ThemedPagedHost: View {
    @ObservedObject var state: PagedHostTheme
    let engine: any PageRenderingProvider

    var body: some View {
        CoreTextPageEngineView(
            engine: engine, pageTurnStyle: .slide, theme: state.theme, playbackHighlight: nil,
            isRTL: false, isDoublePageSpread: false, spreadGutter: 0,
            sessionCoordinator: nil, externalTargetVersion: 0, externalTargetPosition: nil,
            pageTurnCommand: nil, clearExternalTargetPosition: {}, currentPage: .constant(0),
            onPageChanged: { _, _ in }, onTapZone: { _ in }
        )
    }
}

private extension UIViewController {
    func firstDescendant<T: UIViewController>(_ type: T.Type) -> T? {
        for child in children {
            if let match = (child as? T) ?? child.firstDescendant(type) { return match }
        }
        return nil
    }
}
