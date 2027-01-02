import SwiftUI
import Testing
import UIKit
@testable import yuedu_app

@Suite(.serialized)
@MainActor
struct ReaderScrollPresentationTests {
    /// FB-397: text not laid out yet was sized a third short, and a chapter's page total grew
    /// as it was scrolled through (1/20, then 18/27).
    @Test func chapterPageTotalHoldsWhileScrolling() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let size = scene.coordinateSpace.bounds.size
        let html = "<body>" + (0..<220).map { index in
            "<p>「" + String(repeating: "山水風雲日月星辰，", count: 1 + index * 7 % 11) + "春夏秋冬。」</p>"
        }.joined() + "</body>"
        let settings = EPUBTestFixtures.renderSettings()
        let browser = BrowserLayoutPageEngine(
            resource: MockBrowserLayoutResource(chapters: [.init(title: "Pages", href: "0.xhtml", html: html, css: [])]),
            settings: settings, mode: .browserAuto)
        browser.usesViewportScrolling = true
        await browser.start(renderSize: size, bookId: UUID().uuidString)
        let engine = ReaderScrollEngine(pages: browser, renderSettings: settings)
        await engine.start(initialChapter: 0, contentWidth: size.width - 24,
                           viewportExtent: size.height, loadAdjacentChapters: false)
        let controller = ReaderScrollViewController(engine: engine, axis: .vertical,
            sideInsets: .init(left: 12, right: 12), verticalInset: 20, backgroundColor: .white)
        controller.setInitialPosition(chapter: 0, charOffset: 0)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        controller.view.layoutIfNeeded()
        let collection = try #require(controller.view.subviews.compactMap { $0 as? UICollectionView }.first)
        collection.layoutIfNeeded()
        await engine.waitForViewportIdle()
        var totals: [Int] = []
        while true {
            let pagination = try #require(controller.screenPagination(forChapter: 0))
            totals.append(pagination.displayPageCount)
            guard pagination.localPageIndex + 1 < pagination.displayPageCount, totals.count < 100 else { break }
            let y = collection.contentOffset.y + controller.autoScrollViewportHeight
            collection.setContentOffset(CGPoint(x: 0, y: y), animated: false)
            controller.scrollViewDidScroll(collection)
            await engine.waitForViewportIdle()
            collection.layoutIfNeeded()
        }
        #expect(totals.count > 10 && totals.count < 100)
        #expect((totals.max() ?? 0) - (totals.min() ?? 0) <= 1, "\(totals)")
    }

    private struct Reader {
        let browser: BrowserLayoutPageEngine
        let engine: ReaderScrollEngine
        let controller: ReaderScrollViewController
        let collection: UICollectionView
        let window: UIWindow

        @MainActor func close() {
            window.isHidden = true
            window.rootViewController = nil
            browser.cancelPendingWork()
        }
    }

    /// A book of three long chapters, in scroll mode at the start of the second.
    private func openReader() async throws -> Reader {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let size = scene.coordinateSpace.bounds.size
        let texts = (0..<3).map { chapter in
            (0..<150).map { "Chapter \(chapter) paragraph \($0) 中文👩🏽‍💻 reading content." }.joined(separator: "\n")
        }
        let settings = EPUBTestFixtures.renderSettings()
        let chapters = texts.enumerated().map { index, text in
            MockBrowserLayoutResource.Chapter(title: "Chapter \(index)", href: "\(index).xhtml",
                html: "<body><p>" + text.replacingOccurrences(of: "\n", with: "</p><p>") + "</p></body>", css: [])
        }
        let browser = BrowserLayoutPageEngine(resource: MockBrowserLayoutResource(chapters: chapters), settings: settings, mode: .browserAuto)
        browser.usesViewportScrolling = true
        await browser.start(renderSize: size, bookId: UUID().uuidString)
        let engine = ReaderScrollEngine(pages: browser, renderSettings: settings)
        // Start in chapter one: its text and geometry belong to the scroll
        // engine, independently of the paged engine still showing chapter zero.
        await engine.start(initialChapter: 1, contentWidth: size.width - 24,
                           viewportExtent: size.height, loadAdjacentChapters: true)
        let controller = ReaderScrollViewController(engine: engine, axis: .vertical,
            sideInsets: .init(left: 12, right: 12), verticalInset: 20, backgroundColor: .white)
        controller.setInitialBarInsets(.init(topBand: 60, bottomBand: 50, topMargin: 20, bottomMargin: 20))
        controller.setInitialPosition(chapter: 1, charOffset: 0)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.layoutIfNeeded()
        let collection = try #require(controller.view.subviews.compactMap { $0 as? UICollectionView }.first)
        collection.layoutIfNeeded()
        return Reader(browser: browser, engine: engine, controller: controller, collection: collection, window: window)
    }

    @Test func screenPagesAndExcerptsFollowTheScrollChapter() async throws {
        let reader = try await openReader()
        defer { reader.close() }
        let (engine, controller, collection) = (reader.engine, reader.controller, reader.collection)
        let displayedEngine: any PagedReaderEngine = reader.browser
        #expect(controller.autoScrollViewportHeight < reader.window.bounds.height)
        #expect(controller.screenPagination(forChapter: 1)?.localPageIndex == 0)
        #expect(try #require(controller.screenPagination(forChapter: 1)).displayPageCount > 2)
        #expect(controller.screenPagination(forChapter: 99) == nil)

        var committed: CoreTextReadingPosition?
        controller.onProgressCommit = { committed = $0 }
        // Both forward and reverse chapter transitions must ignore currentPage=0.
        for spine in [1, 2, 1, 0] {
            controller.setInitialPosition(chapter: spine, charOffset: 0)
            collection.layoutIfNeeded()
            #expect(controller.screenPagination(forChapter: spine)?.localPageIndex == 0)
            let start = collection.contentOffset
            let pageHeight = controller.autoScrollViewportHeight
            collection.setContentOffset(CGPoint(x: start.x, y: start.y + pageHeight * 1.1), animated: false)
            controller.scrollViewDidEndDecelerating(collection)
            let actual = try #require(committed)
            #expect(actual.spineIndex == spine && actual.charOffset > 0)
            #expect(controller.screenPagination(forChapter: spine)?.localPageIndex == 1)
            let position = ReaderDisplayedPosition.resolve(engine: displayedEngine, currentPage: 0,
                isScrolling: true, sessionLocation: .init(spineIndex: actual.spineIndex, charOffset: actual.charOffset))
            #expect(position == actual)
            let source = try #require(engine.chapterText(forSpine: position.spineIndex))
            let expected = String((source as NSString).substring(from: position.charOffset).prefix(30))
            #expect(ReaderDisplayedPosition.excerpt(in: source, charOffset: position.charOffset) == expected)
            #expect(!expected.isEmpty)
            collection.setContentOffset(start, animated: false)
            controller.scrollViewDidEndDecelerating(collection)
            #expect(controller.screenPagination(forChapter: spine)?.localPageIndex == 0)
        }
        let first = displayedEngine.charOffset(forPage: 0)
        let pagedPosition = ReaderDisplayedPosition.resolve(engine: displayedEngine, currentPage: 0,
            isScrolling: false, sessionLocation: .init(spineIndex: 2, charOffset: 300))
        #expect(pagedPosition == CoreTextReadingPosition(spineIndex: first.spineIndex, charOffset: first.charOffset))
    }

    /// FB-391: the header kept the name of the chapter being left until the text came to rest.
    @Test("the chapter at the top is named while the finger is still down, and the place is saved once it lifts")
    func chapterIsNamedWhileTheTextMoves() async throws {
        let reader = try await openReader()
        defer { reader.close() }
        let (controller, collection) = (reader.controller, reader.collection)
        let session = CoreTextReadingPosition.chapterStart(1)
        let passing = ReaderPassingChapter()
        var shown: [CoreTextReadingPosition] = []
        var committed: [CoreTextReadingPosition] = []
        controller.onChapterShown = { shown.append($0); passing.show($0, session: session) }
        controller.onProgressCommit = { committed.append($0); passing.clear() }

        /// Drags half a page at a time until `count` chapters have been named.
        func drag(_ direction: CGFloat, untilNamed count: Int) async {
            for _ in 0..<200 where shown.count < count {
                collection.contentOffset.y += direction * controller.autoScrollViewportHeight / 2
                collection.layoutIfNeeded()
                await reader.engine.waitForViewportIdle()
            }
        }

        controller.scrollViewWillBeginDragging(collection)
        collection.contentOffset.y += controller.autoScrollViewportHeight
        collection.layoutIfNeeded()
        await reader.engine.waitForViewportIdle()
        #expect(shown.isEmpty, "moving inside the chapter names nothing")

        await drag(1, untilNamed: 1)
        #expect(shown.map(\.spineIndex) == [2])
        #expect(passing.position?.spineIndex == 2)
        #expect(controller.screenPagination(forChapter: 2)?.localPageIndex == 0)

        // Back over the same boundary and forward again, in the same drag.
        await drag(-1, untilNamed: 2)
        #expect(shown.map(\.spineIndex) == [2, 1])
        #expect(try #require(shown.last).charOffset > 0, "it is entered from its end")
        await drag(1, untilNamed: 3)
        #expect(shown.map(\.spineIndex) == [2, 1, 2])
        #expect(committed.isEmpty, "nothing is saved before the finger lifts")

        controller.scrollViewDidEndDragging(collection, willDecelerate: false)
        #expect(committed.map(\.spineIndex) == [2])
        #expect(shown.count == 3, "coming to rest in the chapter already named names nothing")
        #expect(passing.position == nil, "the session's position is what is on screen now")
    }

    /// 自動閱讀 never comes to rest, so without this the header named one chapter for as long as it ran.
    @Test func autoReadNamesTheChaptersItPasses() async throws {
        let reader = try await openReader()
        defer { reader.close() }
        var shown: [Int] = []
        var committed = 0
        reader.controller.onChapterShown = { shown.append($0.spineIndex) }
        reader.controller.onProgressCommit = { _ in committed += 1 }
        for _ in 0..<200 where shown.isEmpty {
            _ = reader.controller.autoScroll(by: reader.controller.autoScrollViewportHeight / 2)
            reader.collection.layoutIfNeeded()
            await reader.engine.waitForViewportIdle()
        }
        #expect(shown == [2])
        #expect(committed == 0)
    }

    @Test("the fixed bars are drawn again when a chapter passes", .timeLimit(.minutes(1)))
    func barsFollowThePassingChapter() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let passing = ReaderPassingChapter()
        let builder = ReaderBarRenderModelBuilder()
        let (named, continuation) = AsyncStream.makeStream(of: Int.self)
        let bars = ReaderPageBarsLayer(
            visibility: ReaderBarVisibility(showsHeader: true, showsFooter: false), drawsFixedBars: true,
            headerTopOffset: 0, footerBottomOffset: 0,
            model: { bar, clock in
                let chapter = passing.position?.spineIndex ?? 0
                continuation.yield(chapter)
                let content = ReaderOverlayContentSnapshot(
                    bookTitle: "", chapterTitle: "Chapter \(chapter)", chapterPage: 1, chapterPageCount: 1,
                    pageScope: .chapterBody, totalProgress: 0, now: clock.now, batteryLevel: nil, isCharging: false,
                    readingDuration: 0, estimatedRemainingTime: nil)
                return builder.model(for: bar, layout: .default, content: content, readerTextColor: .black,
                                     horizontalPadding: 0, svgAssetStore: nil, userInterfaceStyle: .light,
                                     displayScale: 2, bodyFontPostScriptName: nil)
            },
            onClockTick: { _ in })
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: bars)
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }

        // Each loop ends once the bars have been built with that chapter; bars not redrawn run into the time limit.
        for await chapter in named where chapter == 0 { break }
        passing.show(.chapterStart(2), session: .chapterStart(0))
        for await chapter in named where chapter == 2 { break }
    }

    @Test func bookmarkExcerptUsesUTF16AndKeepsWholeGraphemes() {
        let text = "前言👩🏽‍💻正文" + String(repeating: "甲", count: 40)
        let source = text as NSString
        let offset = source.range(of: "正文").location
        #expect(ReaderDisplayedPosition.excerpt(in: text, charOffset: offset) == "正文" + String(repeating: "甲", count: 28))
        #expect(ReaderDisplayedPosition.excerpt(in: text, charOffset: 3).hasPrefix("👩🏽‍💻正文"))
        #expect(ReaderDisplayedPosition.excerpt(in: text, charOffset: source.length).isEmpty)
        #expect(ReaderDisplayedPosition.excerpt(in: text, charOffset: -1).isEmpty)
    }
}
