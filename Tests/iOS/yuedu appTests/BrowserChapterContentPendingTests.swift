import Combine
import Testing
import UIKit
import YueduCoreText
@testable import yuedu_app

/// A chapter whose content has not arrived (an online chapter not downloaded yet) stands on its
/// 載入中 page in the browser engine and is laid out once the content is supplied: in pages, in
/// horizontal scrolling and in vertical scrolling. Never a failure page, and never the legacy
/// engine's.
@Suite(.serialized)
@MainActor
struct BrowserChapterContentPendingTests {
    private func settings(vertical: Bool = false, fontSize: CGFloat = 17) -> ReaderRenderSettings {
        var settings = ReaderRenderSettings(
            theme: "paper", textColor: .black, backgroundColor: .white, fontSize: fontSize, lineHeightMultiple: 1.4,
            lineSpacing: 0, paragraphSpacing: 6, letterSpacing: 0, marginH: 12, marginV: 12, footerHeight: 24,
            contentInsets: UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12))
        if vertical { settings.writingMode = .verticalRTL }
        return settings
    }

    private func chapters(vertical: Bool = false) -> [MockBrowserLayoutResource.Chapter] {
        let css = vertical ? ["html { writing-mode: vertical-rl }"] : []
        return [
            .init(title: "第一章", href: "c0.xhtml", html: "<html><body><p>第一章的內容。</p></body></html>", css: css),
            .init(title: "第二章", href: "c1.xhtml", html: "<html><body><p>第二章的內容。</p></body></html>", css: css),
        ]
    }

    private func makeEngine(
        resource: MockBrowserLayoutResource, settings: ReaderRenderSettings, viewport: Bool = false
    ) async -> BrowserLayoutPageEngine {
        let engine = BrowserLayoutPageEngine(resource: resource, settings: settings, mode: .browserAuto)
        engine.usesViewportScrolling = viewport
        await engine.start(renderSize: CGSize(width: 300, height: 400), bookId: UUID().uuidString)
        return engine
    }

    @Test("a chapter not downloaded stays on 載入中 however often it is asked, then lays out when it arrives")
    func pagedChapterWaitsForItsContent() async throws {
        let resource = MockBrowserLayoutResource(chapters: chapters())
        resource.pendingChapterHTML = [1]
        let engine = await makeEngine(resource: resource, settings: settings())
        defer { engine.cancelPendingWork() }

        for _ in 0..<3 {
            #expect(await engine.preloadChapter(at: 1) == .contentUnavailable)
        }
        #expect(engine.choice(for: 1) == nil, "nothing is decided about a chapter with no content")
        #expect(engine.chapterText(forSpine: 1) == nil)
        #expect(engine.testSessionEnsureTotals[1, default: 0] == 0, "no layout session was started")
        #expect(engine.pageViewController(for: .chapterStart(1)) is PlaceholderPageViewController)

        resource.pendingChapterHTML = []
        #expect(await engine.notifyChapterDataAvailable(at: 1) == .laidOut)
        let text = try #require(engine.chapterText(forSpine: 1))
        #expect(text.contains("第二章的內容"))
        #expect(!(engine.pageViewController(for: .chapterStart(1)) is PlaceholderPageViewController))
    }

    @Test("content gone between admission and layout leaves the chapter unsettled, not failed")
    func contentGoneBeforeLayoutIsNotAFailure() async throws {
        let resource = MockBrowserLayoutResource(chapters: chapters())
        let engine = await makeEngine(resource: resource, settings: settings())
        defer { engine.cancelPendingWork() }
        // Admission reads the chapter; the layout's own read finds it gone (移除下載).
        resource.onChapterHTMLRead = { [unowned resource] index in
            if index == 1, resource.chapterHTMLReads[1] == 2 { resource.pendingChapterHTML.insert(1) }
        }

        #expect(await engine.preloadChapter(at: 1) == .contentUnavailable)
        #expect(engine.choice(for: 1)?.isBrowser == true, "admission decided the chapter before its content went")
        #expect(!(engine.pageViewController(for: .chapterStart(1)) is BrowserChapterFailureViewController))
        // The kept choice goes straight to layout, which finds no content again.
        #expect(await engine.preloadChapter(at: 1) == .contentUnavailable)
        #expect(engine.testSessionEnsureTotals[1, default: 0] == 0)

        resource.onChapterHTMLRead = nil
        resource.pendingChapterHTML = []
        #expect(await engine.notifyChapterDataAvailable(at: 1) == .laidOut)
        #expect(engine.chapterText(forSpine: 1)?.contains("第二章的內容") == true)
    }

    @Test("new content for a browser chapter is laid out by the browser engine alone")
    func changedChapterIsNotLaidOutByTheLegacyEngine() async throws {
        let resource = MockBrowserLayoutResource(chapters: chapters())
        let engine = await makeEngine(resource: resource, settings: settings())
        defer { engine.cancelPendingWork() }
        #expect(await engine.preloadChapter(at: 0).isReady)

        resource.chapters[0] = .init(title: "第一章", href: "c0.xhtml",
                                     html: "<html><body><p>換過的內容。</p></body></html>", css: [])
        await engine.notifyChapterDataChanged(at: 0)
        #expect(engine.chapterText(forSpine: 0)?.contains("換過的內容") == true)
    }

    /// A book of no pages offers no turn, so a reader whose first chapter failed to load could
    /// not step over it.
    @Test("a book whose first chapter never came still has a page for each chapter")
    func firstChapterPendingLeavesPagesToTurn() async throws {
        let resource = MockBrowserLayoutResource(chapters: chapters())
        resource.pendingChapterHTML = [0, 1]
        // As an online book counts: a scan of chapter sizes would number the pages itself.
        resource.progressBasis = .chapters
        let engine = await makeEngine(resource: resource, settings: settings())
        defer { engine.cancelPendingWork() }
        #expect(engine.totalPages == 2)
        #expect(engine.estimatedGlobalPage(for: .chapterStart(1)) == 1)
        #expect(engine.localPosition(for: 1).spineIndex == 1)
    }

    /// The app leaving the foreground retires the preparation (`cancelPendingWork`) while a
    /// font change lays the text out again: the empty engine took the place of the text.
    @Test("a relayout whose preparation is retired prepares the chapter again")
    func retiredRelayoutKeepsText() async throws {
        let resource = MockBrowserLayoutResource(chapters: chapters())
        let settings = settings()
        let browser = await makeEngine(resource: resource, settings: settings, viewport: true)
        defer { browser.cancelPendingWork() }
        let scroll = ReaderScrollEngine(pages: browser, renderSettings: settings)
        await scroll.start(initialChapter: 0, contentWidth: 276, viewportExtent: 400, loadAdjacentChapters: false)
        try #require(scroll.browserChapter(at: 0) != nil)

        var retired = false
        resource.onChapterHTMLRead = { [unowned browser] _ in
            guard !retired else { return }
            retired = true
            browser.cancelPendingWork(cause: .appPhaseChange)
        }
        #expect(await scroll.reslice(restoreAt: 0, contentWidth: 240, viewportExtent: 400))
        #expect(retired, "the relayout read the chapter without being retired")
        #expect(scroll.chapterText(forSpine: 0)?.contains("第一章的內容") == true)
    }

    /// The neighbour's load is retired as the app leaves the foreground, 目錄 goes to it, and the
    /// scroll host is built again for the same engine (pages and back). Kept as a mark on the
    /// chapter, the retired load had `start` ask for the laid-out chapter forever, on the main thread.
    @Test("an engine started again on a chapter laid out since its load was retired shows it", .timeLimit(.minutes(1)))
    func startAgainAfterARetiredLoad() async throws {
        let resource = MockBrowserLayoutResource(chapters: chapters())
        let settings = settings()
        let browser = await makeEngine(resource: resource, settings: settings, viewport: true)
        defer { browser.cancelPendingWork() }
        let scroll = ReaderScrollEngine(pages: browser, renderSettings: settings)
        var retired = false
        resource.onChapterHTMLRead = { [unowned browser] index in
            guard index == 1, !retired else { return }
            retired = true
            browser.cancelPendingWork(cause: .appPhaseChange)
        }
        await scroll.start(initialChapter: 0, contentWidth: 276, viewportExtent: 400)
        try #require(retired && scroll.browserChapter(at: 1) == nil)
        #expect(await scroll.reslice(restoreAt: 1, contentWidth: 276, viewportExtent: 400))
        let shown = scroll.chunks.count
        #expect(await scroll.start(initialChapter: 1, contentWidth: 276, viewportExtent: 400, loadAdjacentChapters: false))
        #expect(scroll.isReady && scroll.chunks.count == shown)
    }

    /// The scroll host's first layout and a refresh come together, at two sizes.
    @Test("a start and a relayout of another size do not retire each other in turn", .timeLimit(.minutes(1)))
    func startYieldsToARelayout() async throws {
        let resource = MockBrowserLayoutResource(chapters: chapters())
        let settings = settings()
        let browser = await makeEngine(resource: resource, settings: settings, viewport: true)
        defer { browser.cancelPendingWork() }
        let scroll = ReaderScrollEngine(pages: browser, renderSettings: settings)
        var started: Task<Bool, Never>?
        resource.onChapterHTMLRead = { [unowned scroll] _ in
            guard started == nil else { return }
            started = Task {
                await scroll.start(initialChapter: 0, contentWidth: 276, viewportExtent: 400, loadAdjacentChapters: false)
            }
        }
        #expect(await scroll.reslice(restoreAt: 0, contentWidth: 200, viewportExtent: 400))
        _ = await started?.value
        #expect(scroll.isReady && scroll.browserChapter(at: 0) != nil)
        #expect(resource.chapterHTMLReads[0, default: 0] < 10, "\(resource.chapterHTMLReads)")
    }

    /// Cancelled inside the layout, the package throws its own error, not `CancellationError`. The
    /// moments swept reach every step of the preparation.
    @Test("a chapter whose layout is cancelled part-way is prepared again, not shown as failed", .timeLimit(.minutes(1)))
    func cancelledLayoutIsNotAFailure() async throws {
        let long = MockBrowserLayoutResource.Chapter(
            title: "第一章", href: "c0.xhtml",
            html: "<html><body>" + String(repeating: "<p>一行接著一行的內容。</p>", count: 1_500) + "</body></html>", css: [])
        let settings = settings()
        for moment in 0..<40 {
            let resource = MockBrowserLayoutResource(chapters: [long])
            let browser = await makeEngine(resource: resource, settings: settings, viewport: true)
            defer { browser.cancelPendingWork() }
            let scroll = ReaderScrollEngine(pages: browser, renderSettings: settings)
            async let started = scroll.start(initialChapter: 0, contentWidth: 276, viewportExtent: 400)
            while resource.chapterHTMLReads[0, default: 0] < 2, !Task.isCancelled { await Task.yield() }
            let cancelAt = ContinuousClock.now + .microseconds(700 * moment)
            while ContinuousClock.now < cancelAt { await Task.yield() }
            browser.cancelPendingWork(cause: .appPhaseChange)
            #expect(await started)
            #expect(scroll.browserChapter(at: 0) != nil, "cancelled at moment \(moment)")
        }
    }

    @Test("a start whose reader closed prepares nothing more", .timeLimit(.minutes(1)))
    func closedReaderIsNotLaidOutAgain() async throws {
        let resource = MockBrowserLayoutResource(chapters: chapters())
        let settings = settings()
        let browser = await makeEngine(resource: resource, settings: settings, viewport: true)
        let scroll = ReaderScrollEngine(pages: browser, renderSettings: settings)
        resource.onChapterHTMLRead = { [unowned browser] _ in browser.cancelPendingWork(cause: .readerTeardown) }
        #expect(await scroll.start(initialChapter: 0, contentWidth: 276, viewportExtent: 400) == false)
        #expect(resource.chapterHTMLReads == [0: 1])
        #expect(!scroll.isReady && scroll.chunks.isEmpty)
    }

    /// Cut short at its first page, then its download removed: the rest cannot be laid out.
    @Test("a chapter cut short whose content is gone waits for it, and is not announced as ready")
    func cutShortChapterWaitsForItsContent() async throws {
        let long = MockBrowserLayoutResource.Chapter(
            title: "第二章", href: "c1.xhtml",
            html: "<html><body>" + String(repeating: "<p>一行接著一行的內容。</p>", count: 200) + "</body></html>", css: [])
        let resource = MockBrowserLayoutResource(chapters: [chapters()[0], long])
        let engine = await makeEngine(resource: resource, settings: settings())
        defer { engine.cancelPendingWork() }
        var cut = false
        engine.onChapterReady = { [unowned engine] spine in
            guard spine == 1, !cut, !engine.chapterIsLaidOut(1) else { return }
            cut = true
            engine.cancelPendingWork(cause: .appPhaseChange)
        }
        _ = await engine.preloadChapter(at: 1)
        try #require(cut, "the first page was not published before the rest")
        let next = try #require(engine.positionAfter(.chapterStart(1)))

        resource.pendingChapterHTML = [1]
        var announced: [Int?] = []
        engine.onChapterReady = { announced.append($0) }
        #expect(await engine.preloadChapter(at: 1) == .contentUnavailable)
        #expect(announced.isEmpty)
        #expect(engine.pageViewController(for: next) is PlaceholderPageViewController)

        resource.pendingChapterHTML = []
        #expect(await engine.notifyChapterDataAvailable(at: 1) == .laidOut)
        #expect(engine.chapterIsLaidOut(1) && engine.pageIndex(for: next) != nil)
    }

    /// A newer relayout with other settings retires the one before it. That one must not prepare
    /// its chapter again: it would hand the page engine its old settings and retire the newer.
    @Test("a relayout a newer one replaced prepares nothing more")
    func replacedRelayoutDoesNotComeBack() async throws {
        let resource = MockBrowserLayoutResource(chapters: chapters())
        let old = settings()
        let browser = await makeEngine(resource: resource, settings: old, viewport: true)
        defer { browser.cancelPendingWork() }
        let scroll = ReaderScrollEngine(pages: browser, renderSettings: old)
        await scroll.start(initialChapter: 0, contentWidth: 276, viewportExtent: 400, loadAdjacentChapters: false)
        let readsBefore = resource.chapterHTMLReads[0, default: 0]

        // The first relayout's read is held; the second starts from inside it, and is waited for.
        var second: Task<Bool, Never>?
        let new = settings(fontSize: 30)
        resource.holdChapterHTMLRead = { [unowned scroll] _ in
            guard second == nil else { return }
            scroll.updateRenderSettings(new)
            let task = Task { await scroll.reslice(restoreAt: 0, contentWidth: 240, viewportExtent: 400) }
            second = task
            _ = await task.value
        }
        #expect(await scroll.reslice(restoreAt: 0, contentWidth: 200, viewportExtent: 400) == false)
        #expect(await second?.value == true)
        #expect(browser.renderSettings.fontSize == 30)
        #expect(scroll.chapterText(forSpine: 0)?.contains("第一章的內容") == true)
        #expect(resource.chapterHTMLReads[0, default: 0] == readsBefore + 2, "one read each")
    }

    /// Settings changed while a relayout prepares, its own relayout still to come: the one under
    /// way ends, and the text on screen stays until the next.
    @Test("a relayout new settings retired keeps the text on screen")
    func relayoutRetiredBySettingsKeepsText() async throws {
        let resource = MockBrowserLayoutResource(chapters: chapters())
        let old = settings()
        let browser = await makeEngine(resource: resource, settings: old, viewport: true)
        defer { browser.cancelPendingWork() }
        let scroll = ReaderScrollEngine(pages: browser, renderSettings: old)
        await scroll.start(initialChapter: 0, contentWidth: 276, viewportExtent: 400, loadAdjacentChapters: false)
        let shown = scroll.chunks.count
        let new = settings(fontSize: 30)
        var changed = false
        resource.onChapterHTMLRead = { [unowned browser, unowned scroll] _ in
            guard !changed else { return }
            changed = true
            // As `EPUBPageRenderer.updateRenderSettings`.
            browser.updateRenderSettings(new)
            scroll.updateRenderSettings(new)
        }
        #expect(await scroll.reslice(restoreAt: 0, contentWidth: 200, viewportExtent: 400) == false)
        #expect(changed)
        #expect(browser.renderSettings.fontSize == 30, "the old settings went back to the page engine")
        #expect(scroll.chunks.count == shown && scroll.browserChapter(at: 0) != nil)
    }

    /// A segment of the other writing mode is on screen (`EPUBPageRenderer.scrollSegmentMode`), and
    /// a neighbour's arrival refreshes the reader with the book's: the page engine takes it, the
    /// scroll engine keeps the segment's, and no relayout follows.
    @Test("a refresh in the book's writing mode does not end a segment's layout", .timeLimit(.minutes(1)))
    func segmentSurvivesARefreshInTheBooksMode() async throws {
        let resource = MockBrowserLayoutResource(chapters: chapters())
        let segment = settings()
        let browser = await makeEngine(resource: resource, settings: segment, viewport: true)
        defer { browser.cancelPendingWork() }
        let scroll = ReaderScrollEngine(pages: browser, renderSettings: segment)
        let book = settings(vertical: true)
        var refreshes = 1
        resource.onChapterHTMLRead = { [unowned browser] _ in
            guard refreshes > 0 else { return }
            refreshes -= 1
            browser.cancelPendingWork(cause: .refreshTransaction)
            browser.updateRenderSettings(book)
        }
        #expect(await scroll.start(initialChapter: 0, contentWidth: 276, viewportExtent: 400, loadAdjacentChapters: false))
        #expect(refreshes == 0 && scroll.isReady && scroll.browserChapter(at: 0) != nil)

        refreshes = 1
        #expect(await scroll.reslice(restoreAt: 0, contentWidth: 200, viewportExtent: 400))
        #expect(refreshes == 0 && scroll.browserChapter(at: 0) != nil)
        #expect(browser.renderSettings.writingMode == .horizontal)
    }

    @Test("horizontal scrolling stands a chapter not downloaded on 載入中 and asks for it")
    func horizontalScrollAsksForTheChapter() async throws {
        let resource = MockBrowserLayoutResource(chapters: chapters())
        resource.pendingChapterHTML = [1]
        let settings = settings()
        let browser = await makeEngine(resource: resource, settings: settings, viewport: true)
        defer { browser.cancelPendingWork() }
        let scroll = ReaderScrollEngine(pages: browser, renderSettings: settings)
        var required: [Int] = []
        scroll.onChapterContentRequired = { required.append($0) }

        await scroll.start(initialChapter: 1, contentWidth: 276, viewportExtent: 400, loadAdjacentChapters: false)
        #expect(required == [1])
        #expect(!scroll.chunks.isEmpty, "the 載入中 placeholder stands in for the chapter")
        #expect(scroll.browserChapter(at: 1) == nil)
        #expect(await browser.preloadChapter(at: 1) == .contentUnavailable)

        resource.pendingChapterHTML = []
        #expect(await scroll.retryChapterIfNeeded(1))
        #expect(scroll.browserChapter(at: 1) != nil)
        #expect(scroll.chapterText(forSpine: 1)?.contains("第二章的內容") == true)
    }

    /// The neighbour's download arrives as the reader leaves the app, which retires its layout. Its
    /// 載入中 row is the last one, so no scrolling asks for it again, and neither does the download.
    @Test("a downloaded neighbour whose layout is retired is laid out all the same", .timeLimit(.minutes(1)))
    func retiredNeighbourIsLaidOut() async throws {
        let resource = MockBrowserLayoutResource(chapters: chapters())
        resource.pendingChapterHTML = [1]
        let settings = settings()
        let browser = await makeEngine(resource: resource, settings: settings, viewport: true)
        defer { browser.cancelPendingWork() }
        let scroll = ReaderScrollEngine(pages: browser, renderSettings: settings)
        await scroll.start(initialChapter: 0, contentWidth: 276, viewportExtent: 400)
        try #require(scroll.placeholder(ofChapter: 1) == .loading)

        resource.pendingChapterHTML = []
        var retired = false
        resource.onChapterHTMLRead = { [unowned browser] index in
            guard index == 1, !retired else { return }
            retired = true
            browser.cancelPendingWork(cause: .appPhaseChange)
        }
        #expect(await scroll.retryChapterIfNeeded(1))
        #expect(retired, "the retry read the chapter without being retired")
        #expect(scroll.placeholder(ofChapter: 1) == nil)
        #expect(scroll.chapterText(forSpine: 1)?.contains("第二章的內容") == true)
    }

    @Test("a downloaded neighbour's layout is not begun again once the reader closed", .timeLimit(.minutes(1)))
    func closedReaderDoesNotRetryTheNeighbour() async throws {
        let resource = MockBrowserLayoutResource(chapters: chapters())
        resource.pendingChapterHTML = [1]
        let settings = settings()
        let browser = await makeEngine(resource: resource, settings: settings, viewport: true)
        let scroll = ReaderScrollEngine(pages: browser, renderSettings: settings)
        await scroll.start(initialChapter: 0, contentWidth: 276, viewportExtent: 400)
        let readsBefore = resource.chapterHTMLReads[1, default: 0]

        resource.pendingChapterHTML = []
        resource.onChapterHTMLRead = { [unowned browser] _ in browser.cancelPendingWork(cause: .readerTeardown) }
        #expect(await scroll.retryChapterIfNeeded(1) == false)
        #expect(resource.chapterHTMLReads[1] == readsBefore + 1)
    }

    /// The relayout replaces every row, the neighbour's 載入中 one too: the retry leaves the chapter
    /// to it, and the neighbour is loaded as any chapter not on screen yet.
    @Test("a relayout under way takes a retired neighbour over from its retry", .timeLimit(.minutes(1)))
    func relayoutTakesTheRetiredNeighbourOver() async throws {
        let resource = MockBrowserLayoutResource(chapters: chapters())
        resource.pendingChapterHTML = [1]
        let settings = settings()
        let browser = await makeEngine(resource: resource, settings: settings, viewport: true)
        defer { browser.cancelPendingWork() }
        let scroll = ReaderScrollEngine(pages: browser, renderSettings: settings)
        await scroll.start(initialChapter: 0, contentWidth: 276, viewportExtent: 400)
        resource.pendingChapterHTML = []

        // The relayout's read of chapter 0 is held while the neighbour's retry runs and is retired
        // with it.
        var retried: Bool?
        var retired = false
        resource.onChapterHTMLRead = { [unowned browser] index in
            guard index == 1, !retired else { return }
            retired = true
            browser.cancelPendingWork(cause: .appPhaseChange)
        }
        resource.holdChapterHTMLRead = { [unowned scroll] index in
            guard index == 0, retried == nil else { return }
            retried = false
            retried = await scroll.retryChapterIfNeeded(1)
        }
        #expect(await scroll.reslice(restoreAt: 0, contentWidth: 240, viewportExtent: 400))
        #expect(retired && retried == false)
        #expect(scroll.placeholder(ofChapter: 1) == nil && scroll.browserChapter(at: 1) == nil)
        scroll.ensureChapterAhead(of: 0)
        for await items in scroll.$chunks.values where items.contains(where: { $0.chapterIndex == 1 }) { break }
        #expect(scroll.chapterText(forSpine: 1)?.contains("第二章的內容") == true)
    }

    @Test("vertical scrolling stands a chapter not downloaded on 載入中, never on the legacy engine")
    func verticalScrollAsksForTheChapter() async throws {
        let resource = MockBrowserLayoutResource(chapters: chapters(vertical: true))
        resource.pendingChapterHTML = [1]
        let settings = settings(vertical: true)
        let pages = await makeEngine(resource: resource, settings: settings)
        defer { pages.cancelPendingWork() }
        let scroll = ReaderScrollEngine(pages: pages, renderSettings: settings)
        var required: [Int] = []
        scroll.onChapterContentRequired = { required.append($0) }

        await scroll.start(initialChapter: 1, contentWidth: 400, viewportExtent: 300, loadAdjacentChapters: false)
        #expect(required == [1])
        #expect(scroll.browserChapter(at: 1) == nil)

        resource.pendingChapterHTML = []
        #expect(await scroll.retryChapterIfNeeded(1))
        #expect(scroll.browserChapter(at: 1) != nil)
        #expect(scroll.chapterText(forSpine: 1)?.contains("第二章的內容") == true)
    }
}
