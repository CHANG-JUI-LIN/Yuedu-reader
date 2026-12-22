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
        resource.onChapterHTMLRead = { [unowned browser] _ in
            guard !changed else { return }
            changed = true
            browser.updateRenderSettings(new)
        }
        #expect(await scroll.reslice(restoreAt: 0, contentWidth: 200, viewportExtent: 400) == false)
        #expect(changed)
        #expect(browser.renderSettings.fontSize == 30, "the old settings went back to the page engine")
        #expect(scroll.chunks.count == shown && scroll.browserChapter(at: 0) != nil)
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
