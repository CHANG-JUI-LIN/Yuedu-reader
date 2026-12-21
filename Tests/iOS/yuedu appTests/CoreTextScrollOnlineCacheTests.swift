@testable import YueduCoreText
import Combine
import Foundation
import os
import Testing
import UIKit
@testable import yuedu_app

/// Scroll mode's chapter loading on the browser engine: a chapter not downloaded stands on its
/// 載入中 placeholder and takes its slot when it arrives, a chapter that cannot be read stands on
/// a failure block, and a late or cancelled load never installs obsolete content.
@MainActor
struct CoreTextScrollOnlineCacheTests {
    private func resource(_ bodies: [Int: String], count: Int) -> MockBrowserLayoutResource {
        let resource = MockBrowserLayoutResource(chapters: (0..<count).map {
            ScrollTestSupport.chapter("Chapter \($0)", [bodies[$0] ?? ""])
        })
        resource.pendingChapterHTML = Set((0..<count).filter { bodies[$0] == nil })
        return resource
    }

    private func supply(_ body: String, chapter: Int, to resource: MockBrowserLayoutResource) {
        resource.chapters[chapter] = ScrollTestSupport.chapter("Chapter \(chapter)", [body])
        resource.pendingChapterHTML.remove(chapter)
    }

    @Test("scroll engine requests uncached online chapter then retries insertion after cache is ready")
    func requestsMissingChapterAndRetriesAfterReady() async throws {
        let resource = resource([1: "Next chapter body"], count: 2)
        let (engine, browser) = await ScrollTestSupport.engines(resource, settings: makeSettings())
        defer { browser.cancelPendingWork() }
        var requestedChapters: [Int] = []
        engine.onChapterContentRequired = { requestedChapters.append($0) }

        await engine.start(initialChapter: 1, contentWidth: 320, viewportExtent: 480)

        #expect(requestedChapters == [0])
        // An uncached chapter occupies its slot with a 載入中 placeholder instead of
        // contributing nothing, so it has a range but not its body.
        #expect(engine.chapterRanges[0] != nil)
        #expect(engine.placeholder(ofChapter: 0) == .loading)
        #expect(!ScrollTestSupport.renderedText(in: engine).contains("Previous chapter body"))
        #expect(engine.chapterRanges[1] != nil)

        supply("Previous chapter body", chapter: 0, to: resource)
        let didRetry = await engine.retryChapterIfNeeded(0)

        #expect(didRetry)
        #expect(engine.chapterRanges[0] != nil)
        #expect(engine.chunks.first?.chapterIndex == 0)
        #expect(ScrollTestSupport.renderedText(in: engine).contains("Previous chapter body"))
    }

    /// Vertical text reaches the failure by the layout outcome, horizontal by the thrown read.
    @Test("a chapter whose build throws stands on a failure block and is not built again on every scroll",
          arguments: [ReaderWritingMode.horizontal, .verticalRTL])
    func failedChapterShowsFailureBlockOnce(writingMode: ReaderWritingMode) async throws {
        let resource = resource([0: "First chapter body", 1: "Second chapter body"], count: 2)
        resource.failChapterHTML = [1]
        let (engine, browser) = await ScrollTestSupport.engines(resource, settings: makeSettings(writingMode))
        defer { browser.cancelPendingWork() }

        await engine.start(initialChapter: 0, contentWidth: 320, viewportExtent: 480)
        await engine.waitForViewportIdle()

        // It had contributed nothing: a blank gap with nothing saying a chapter was missing.
        #expect(engine.placeholder(ofChapter: 1) == .failed)
        let text = try #require(ScrollTestSupport.placeholderText(in: engine, chapter: 1))
        #expect(text.contains(localized("章節載入失敗")))
        #expect(text.contains("Chapter 1"))
        #expect(engine.chapterText(forSpine: 1) == nil, "the failure block is not the chapter's text")
        let reads = resource.chapterHTMLReads[1, default: 0]
        for _ in 0..<5 { engine.ensureChapterAhead(of: 0) }
        await engine.waitForViewportIdle()
        #expect(resource.chapterHTMLReads[1, default: 0] == reads, "a failed chapter was read again on a scroll near it")
    }

    @Test("arriving chapter content takes its placeholder's slot instead of an end")
    func arrivingChapterReplacesPlaceholderInPlace() async throws {
        // Both chapters start uncached, so both are appended as placeholders in order.
        // Chapter 0 was first requested with `prepend == false`; re-deriving head/tail
        // from that flag appended its body *after* chapter 1's placeholder, which is how
        // the reader ended up showing chapter 2 above chapter 1.
        let resource = resource([:], count: 2)
        let (engine, browser) = await ScrollTestSupport.engines(resource, settings: makeSettings())
        defer { browser.cancelPendingWork() }

        await engine.start(initialChapter: 0, contentWidth: 320, viewportExtent: 480)

        #expect(engine.chunks.first?.chapterIndex == 0)
        #expect(engine.chunks.last?.chapterIndex == 1)

        supply("First chapter body", chapter: 0, to: resource)
        let didRetry = await engine.retryChapterIfNeeded(0)

        #expect(didRetry)
        let firstRange = try #require(engine.chapterRanges[0])
        let secondRange = try #require(engine.chapterRanges[1])
        #expect(firstRange.upperBound <= secondRange.lowerBound)
        #expect(engine.chunks.first?.chapterIndex == 0)
        #expect(ScrollTestSupport.renderedText(in: engine).contains("First chapter body"))
    }

    @Test("current online scroll chapter closes its pending load when cache becomes ready")
    func currentMissingChapterClosesPendingLoadAfterReady() async throws {
        let book = MutableOnlineBook(chapterCount: 2, bodies: [1: "Next chapter body"])
        let renderer = EPUBPageRenderer()
        renderer.loadWithProvider(
            contentProvider: book, chapterSourceHrefs: [nil, nil],
            bookIdentifier: UUID().uuidString, renderSize: CGSize(width: 320, height: 480),
            settings: makeSettings(), continuousScrolling: true, movesLegacyText: { _, _ in }
        )
        defer { renderer.engine?.cancelPendingWork(cause: .readerTeardown) }
        let engine = try #require(renderer.scrollEngine)
        var requestedChapters: [Int] = []
        engine.onChapterContentRequired = { requestedChapters.append($0) }

        await engine.start(initialChapter: 0, contentWidth: 320, viewportExtent: 480)

        #expect(requestedChapters.contains(0))
        // An uncached chapter stands up a 載入中 placeholder *in chapter order* — so chapter 0 is
        // the first row instead of being appended below chapter 1
        // (`CoreTextScrollEngine.insertionIndex(forChapter:)`).
        #expect(engine.chapterRanges[0] != nil)
        #expect(engine.chunks.first?.chapterIndex == 0)

        book.bodies[0] = "Current chapter body"
        // Chapter *supply* is deliberately not part of `refresh` — `prepareScroll` says so, and the
        // reason is that a refresh transaction is latest-wins, so loading from inside it let one
        // chapter's arrival cancel another's mid-load. `ReaderView` drives this call from the
        // chapter-ready event, so the test drives it too; without it the placeholder is never
        // swapped and the reader keeps showing 載入中.
        #expect(await engine.retryChapterIfNeeded(0))

        // `refresh` on the *visible* chapter returns `.requiresVisibleCommit`, which parks the
        // continuation until a view reports the commit back. No view exists here to close the
        // handshake, so the test drives both halves, the way `ReaderRenderRefreshTests` does.
        let refreshTask = Task {
            await renderer.refresh(
                ReaderRenderRefreshRequest(
                    intent: .chapterContent(0),
                    mode: .scroll,
                    settings: makeSettings(),
                    position: .chapterStart(0),
                    viewportSize: CGSize(width: 320, height: 480)
                )
            )
        }
        let commit = await waitForScrollVisibleCommit(renderer)
        renderer.finishVisibleRefresh(
            transactionID: commit.transactionID,
            outcome: .applied
        )
        let result = await refreshTask.value

        #expect(result == .completed(transactionID: 1))
        #expect(renderer.pendingVisibleRefreshCommit == nil)
        #expect(engine.chapterRanges[0] != nil)
        #expect(engine.chunks.first?.chapterIndex == 0)
        #expect(ScrollTestSupport.renderedText(in: engine).contains("Current chapter body"))
    }

    @Test("refreshing a loaded scroll chapter replaces its rendered content")
    func refreshingLoadedChapterReplacesRenderedContent() async throws {
        let resource = resource([0: "Old chapter body"], count: 1)
        let (engine, browser) = await ScrollTestSupport.engines(resource, settings: makeSettings())
        defer { browser.cancelPendingWork() }
        let expectedPosition = CoreTextReadingPosition(
            spineIndex: 0,
            charOffset: 4
        )
        var restoredPosition: CoreTextReadingPosition?
        let eventCancellable = engine.events.sink { event in
            if case .reset(let position) = event {
                restoredPosition = position
            }
        }
        defer { eventCancellable.cancel() }

        await engine.start(initialChapter: 0, contentWidth: 320, viewportExtent: 480)
        #expect(ScrollTestSupport.renderedText(in: engine).contains("Old chapter body"))

        // As the renderer's chapter-content refresh does: the chapter's layout is dropped and the
        // host reslices at the reader's place.
        supply("New chapter body", chapter: 0, to: resource)
        engine.invalidateChapterDocument(at: 0)
        #expect(await engine.reslice(restoreAt: 0, contentWidth: 320, restorePosition: expectedPosition))

        let refreshedText = ScrollTestSupport.renderedText(in: engine)
        #expect(refreshedText.contains("New chapter body"))
        #expect(!refreshedText.contains("Old chapter body"))
        #expect(restoredPosition == expectedPosition)
    }

    private func makeSettings(_ writingMode: ReaderWritingMode = .horizontal) -> ReaderRenderSettings {
        ReaderRenderSettings(
            theme: "test",
            textColor: .label,
            backgroundColor: .systemBackground,
            fontSize: 18,
            lineHeightMultiple: 1.4,
            lineSpacing: 2,
            paragraphSpacing: 8,
            letterSpacing: 0,
            marginH: 20,
            marginV: 20,
            footerHeight: 0,
            contentInsets: .zero,
            writingMode: writingMode
        )
    }

    @Test("A chapter build finishing after reslice cannot append obsolete content")
    func obsoleteBuildCannotOverwriteReslice() async throws {
        let resource = resource([0: "Obsolete chapter body"], count: 1)
        let (engine, browser) = await ScrollTestSupport.engines(resource, settings: makeSettings())
        defer { browser.cancelPendingWork() }
        let hold = ReadHold()
        resource.holdChapterHTMLRead = { _ in await hold.holdFirst() }
        let initialLoad = Task {
            await engine.start(initialChapter: 0, contentWidth: 320, viewportExtent: 480, loadAdjacentChapters: false)
        }
        await hold.waitUntilHeld()

        supply("Replacement chapter", chapter: 0, to: resource)
        engine.invalidateChapterDocument(at: 0)
        #expect(await engine.reslice(restoreAt: 0, contentWidth: 280))
        let installedChunkCount = engine.chunks.count
        hold.release()
        await initialLoad.value

        #expect(ScrollTestSupport.renderedText(in: engine) == "Replacement chapter")
        #expect(engine.chunks.count == installedChunkCount)
        #expect(engine.chapterRanges[0] == 0..<engine.chunks.count)
        #expect(engine.characterCount(forChapter: 0) == "Replacement chapter".utf16.count)
    }

    @Test("Cancelling initial scroll load cannot install its late document")
    func cancelledStartCannotInstallContent() async {
        let resource = resource([0: "Obsolete chapter body"], count: 1)
        let (engine, browser) = await ScrollTestSupport.engines(resource, settings: makeSettings())
        defer { browser.cancelPendingWork() }
        let hold = ReadHold()
        resource.holdChapterHTMLRead = { _ in await hold.holdFirst() }
        let initialLoad = Task {
            await engine.start(initialChapter: 0, contentWidth: 320, viewportExtent: 480, loadAdjacentChapters: false)
        }
        await hold.waitUntilHeld()
        initialLoad.cancel()
        hold.release()
        await initialLoad.value

        #expect(engine.chunks.isEmpty)
        #expect(engine.chapterRanges.isEmpty)
        #expect(!engine.isReady)
    }
}

/// Holds the first read it is handed until `release`, by a real continuation.
@MainActor
private final class ReadHold {
    private var reads = 0
    private var held: CheckedContinuation<Void, Never>?
    private var heldWaiter: CheckedContinuation<Void, Never>?
    private var isHeld = false

    func holdFirst() async {
        reads += 1
        guard reads == 1 else { return }
        await withCheckedContinuation { continuation in
            held = continuation
            isHeld = true
            heldWaiter?.resume()
            heldWaiter = nil
        }
    }

    func waitUntilHeld() async {
        guard !isHeld else { return }
        await withCheckedContinuation { heldWaiter = $0 }
    }

    func release() {
        held?.resume()
        held = nil
    }
}

/// Waits for `refresh` to park a visible commit, so the test can close the handshake a real view
/// would close. Mirrors the helper in `ReaderRenderRefreshTests`, which is file-private there.
@MainActor
private func waitForScrollVisibleCommit(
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
