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
    private func settings(vertical: Bool = false) -> ReaderRenderSettings {
        var settings = ReaderRenderSettings(
            theme: "paper", textColor: .black, backgroundColor: .white, fontSize: 17, lineHeightMultiple: 1.4,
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
    ) async -> (engine: BrowserLayoutPageEngine, builder: MockAttributedStringBuilder, delegate: CoreTextPageEngine) {
        let builder = MockAttributedStringBuilder(texts: ["Legacy must not build this", "Legacy must not build this"])
        let delegate = CoreTextPageEngine(attributedBuilder: builder, renderSettings: settings,
            offsetStore: CharOffsetStore(directoryURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("bl-pending-\(UUID().uuidString)")))
        let engine = BrowserLayoutPageEngine(resource: resource, delegate: delegate, settings: settings, mode: .browserAuto)
        engine.usesViewportScrolling = viewport
        await engine.start(renderSize: CGSize(width: 300, height: 400), bookId: UUID().uuidString)
        return (engine, builder, delegate)
    }

    @Test("a chapter not downloaded stays on 載入中 however often it is asked, then lays out when it arrives")
    func pagedChapterWaitsForItsContent() async throws {
        let resource = MockBrowserLayoutResource(chapters: chapters())
        resource.pendingChapterHTML = [1]
        let (engine, builder, _) = await makeEngine(resource: resource, settings: settings())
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
        #expect(builder.buildCounts.isEmpty, "the legacy engine built \(builder.buildCounts)")
    }

    @Test("content gone between admission and layout leaves the chapter unsettled, not failed")
    func contentGoneBeforeLayoutIsNotAFailure() async throws {
        let resource = MockBrowserLayoutResource(chapters: chapters())
        let (engine, builder, _) = await makeEngine(resource: resource, settings: settings())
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
        #expect(builder.buildCounts.isEmpty)
    }

    @Test("new content for a browser chapter is laid out by the browser engine alone")
    func changedChapterIsNotLaidOutByTheLegacyEngine() async throws {
        let resource = MockBrowserLayoutResource(chapters: chapters())
        let (engine, builder, delegate) = await makeEngine(resource: resource, settings: settings())
        defer { engine.cancelPendingWork() }
        #expect(await engine.preloadChapter(at: 0).isReady)

        resource.chapters[0] = .init(title: "第一章", href: "c0.xhtml",
                                     html: "<html><body><p>換過的內容。</p></body></html>", css: [])
        await engine.notifyChapterDataChanged(at: 0)
        #expect(engine.chapterText(forSpine: 0)?.contains("換過的內容") == true)
        #expect(builder.buildCounts.isEmpty, "the legacy engine built \(builder.buildCounts)")
        #expect(delegate.layouts[0] == nil)
    }

    @Test("horizontal scrolling stands a chapter not downloaded on 載入中 and asks for it")
    func horizontalScrollAsksForTheChapter() async throws {
        let resource = MockBrowserLayoutResource(chapters: chapters())
        resource.pendingChapterHTML = [1]
        let settings = settings()
        let (browser, builder, _) = await makeEngine(resource: resource, settings: settings, viewport: true)
        defer { browser.cancelPendingWork() }
        let scroll = CoreTextScrollEngine(builder: builder, renderSettings: settings)
        scroll.browserAutoEngine = browser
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
        #expect(builder.buildCounts.isEmpty, "the legacy engine built \(builder.buildCounts)")
    }

    @Test("vertical scrolling stands a chapter not downloaded on 載入中, never on the legacy engine")
    func verticalScrollAsksForTheChapter() async throws {
        let resource = MockBrowserLayoutResource(chapters: chapters(vertical: true))
        resource.pendingChapterHTML = [1]
        let settings = settings(vertical: true)
        let (pages, builder, _) = await makeEngine(resource: resource, settings: settings)
        defer { pages.cancelPendingWork() }
        let scroll = CoreTextScrollEngine(builder: builder, renderSettings: settings)
        scroll.browserAutoEngine = pages
        var required: [Int] = []
        scroll.onChapterContentRequired = { required.append($0) }

        await scroll.start(initialChapter: 1, contentWidth: 400, viewportExtent: 300, loadAdjacentChapters: false)
        #expect(required == [1])
        #expect(scroll.browserChapter(at: 1) == nil)
        #expect(builder.buildCounts.isEmpty, "the legacy engine built \(builder.buildCounts)")

        resource.pendingChapterHTML = []
        #expect(await scroll.retryChapterIfNeeded(1))
        #expect(scroll.browserChapter(at: 1) != nil)
        #expect(scroll.chapterText(forSpine: 1)?.contains("第二章的內容") == true)
        #expect(builder.buildCounts.isEmpty, "the legacy engine built \(builder.buildCounts)")
    }
}
