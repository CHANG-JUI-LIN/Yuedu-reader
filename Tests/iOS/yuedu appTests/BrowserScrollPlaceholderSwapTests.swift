import Combine
import Testing
import UIKit
import YueduCoreText
@testable import yuedu_app

/// An online chapter not downloaded yet stands in scroll mode on its 載入中 placeholder row.
/// When its content arrives the browser engine's tiles take its place. Their first row had the
/// placeholder's identity (chapter, row 0), so the geometry commit kept the placeholder's cell:
/// the text was painted over it, and VoiceOver read 載入中. And the reader, sent to a place
/// inside the chapter, was left at the top of the chapter that arrived first.
@Suite(.serialized)
@MainActor
struct BrowserScrollPlaceholderSwapTests {
    private static let paragraphs = (0..<60).map { "第\($0)段：" + String(repeating: "風穿過山林，江水映著月光。", count: 4) }

    private func settings() -> ReaderRenderSettings {
        ReaderRenderSettings(
            theme: "paper", textColor: .black, backgroundColor: .white, fontSize: 17, lineHeightMultiple: 1.4,
            lineSpacing: 0, paragraphSpacing: 6, letterSpacing: 0, marginH: 12, marginV: 12, footerHeight: 24,
            contentInsets: UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12))
    }

    @Test("a chapter arriving onto its 載入中 placeholder gets the browser engine's cells and keeps the place")
    func arrivingChapterReplacesThePlaceholderCell() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let size = scene.coordinateSpace.bounds.size
        let body = Self.paragraphs.map { "<p>\($0)</p>" }.joined()
        let resource = MockBrowserLayoutResource(chapters: [
            .init(title: "第一章", href: "c0.xhtml", html: "<html><body><p>第一章。</p></body></html>", css: []),
            .init(title: "第二章", href: "c1.xhtml", html: "<html><body>\(body)</body></html>", css: []),
        ])
        resource.pendingChapterHTML = [1]
        let settings = settings()
        let browser = BrowserLayoutPageEngine(resource: resource, settings: settings, mode: .browserAuto)
        browser.usesViewportScrolling = true
        await browser.start(renderSize: size, bookId: UUID().uuidString)
        defer { browser.cancelPendingWork() }
        let engine = ReaderScrollEngine(pages: browser, renderSettings: settings)
        await engine.start(initialChapter: 1, contentWidth: size.width - 24,
                           viewportExtent: size.height, loadAdjacentChapters: false)
        #expect(engine.placeholder(ofChapter: 1) == .loading)

        // The place: paragraph 30's start, past several screens of the chapter.
        let place = Self.paragraphs.prefix(30).map { ($0 as NSString).length }.reduce(0, +)
        let controller = ReaderScrollViewController(engine: engine, axis: .vertical,
            sideInsets: .init(left: 12, right: 12), verticalInset: 20, backgroundColor: .white)
        controller.setInitialPosition(chapter: 1, charOffset: place)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        controller.view.layoutIfNeeded()
        let collection = try #require(controller.view.subviews.compactMap { $0 as? UICollectionView }.first)
        collection.layoutIfNeeded()
        #expect(collection.visibleCells.contains { $0 is ScrollChapterPlaceholderCell }, "the placeholder is on screen")

        resource.pendingChapterHTML = []
        #expect(await engine.retryChapterIfNeeded(1))
        await engine.waitForViewportIdle()
        controller.view.layoutIfNeeded()
        collection.layoutIfNeeded()

        #expect(engine.placeholder(ofChapter: 1) == nil)
        let cells = collection.visibleCells
        #expect(!cells.contains { $0 is ScrollChapterPlaceholderCell },
                "no placeholder cell is left: \(cells.map { String(describing: type(of: $0)) })")
        let tiles = cells.compactMap { $0 as? BrowserScrollTileCell }
        #expect(!tiles.isEmpty)
        let spoken = tiles.compactMap(\.interactiveView.accessibilityLabel).joined()
        #expect(spoken.contains("第30段"), "VoiceOver reads the chapter: \(spoken.prefix(120))")
        #expect(!spoken.contains(localized("載入中…")))
        let saved = try #require(controller.positionForPersistence())
        #expect(saved.spineIndex == 1)
        #expect(abs(saved.charOffset - place) < (Self.paragraphs[30] as NSString).length,
                "the reader stays at paragraph 30: saved \(saved.charOffset), place \(place)")
    }

    // MARK: - A jump among chapters not downloaded (FB-399, FB-236)

    private struct Reader {
        let resource: MockBrowserLayoutResource
        let browser: BrowserLayoutPageEngine
        let engine: ReaderScrollEngine
        let controller: ReaderScrollViewController
        let collection: UICollectionView
        let window: UIWindow

        /// How far below the top of the page the chapter's first row stands, its gap left out.
        @MainActor func top(ofChapter spine: Int) -> CGFloat? {
            guard let row = engine.chapterRanges[spine]?.first,
                  let frame = collection.layoutAttributesForItem(at: IndexPath(item: row, section: 0))?.frame else { return nil }
            let gap = row > 0 ? ReaderScrollViewController.chapterGap : 0
            return frame.minY + gap - collection.contentOffset.y - collection.adjustedContentInset.top
        }

        @MainActor func shownPlaceholders() -> [Int] {
            collection.layoutIfNeeded()
            return collection.visibleCells.compactMap { ($0 as? ScrollChapterPlaceholderCell)?.placeholder?.chapterIndex }.sorted()
        }

        /// Placeholder rows drawn on the page that the collection view no longer counts among its
        /// cells: nothing would ever take one away.
        @MainActor func strayPlaceholders() -> [Int] {
            collection.layoutIfNeeded()
            let cells = Set(collection.visibleCells.map(ObjectIdentifier.init))
            return collection.subviews.compactMap { $0 as? ScrollChapterPlaceholderCell }
                .filter { !$0.isHidden && $0.alpha > 0 && $0.frame.intersects(collection.bounds)
                    && !cells.contains(ObjectIdentifier($0)) }
                .map { $0.placeholder?.chapterIndex ?? -1 }
        }

        @MainActor func arrive(_ spine: Int) async -> Bool {
            resource.pendingChapterHTML.remove(spine)
            let laidOut = await engine.retryChapterIfNeeded(spine)
            await engine.waitForViewportIdle()
            controller.view.layoutIfNeeded()
            collection.layoutIfNeeded()
            return laidOut
        }

        @MainActor func close() {
            window.isHidden = true
            window.rootViewController = nil
            browser.cancelPendingWork()
        }
    }

    /// 目錄 to chapter 2 of five, none of them downloaded, the neighbours asked for as the reader does.
    /// `endingShort`: chapter 2 is the book's last, and one line.
    /// `animationSpeed`: of whatever the page animates; slowed, an animation is sure to be running
    /// still when the next thing happens.
    private func jumpToChapterNotDownloaded(charOffset: Int = 0, endingShort: Bool = false,
                                            animationSpeed: Float = 1) async throws -> Reader {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let size = scene.coordinateSpace.bounds.size
        let resource = MockBrowserLayoutResource(chapters: (0..<(endingShort ? 3 : 5)).map { index in
            .init(title: "第\(index)章", href: "c\(index).xhtml",
                  html: "<html><body>\(Self.paragraphs.prefix(endingShort && index == 2 ? 1 : 60).map { "<p>\(index)之\($0)</p>" }.joined())</body></html>", css: [])
        })
        resource.pendingChapterHTML = Set(0..<(endingShort ? 3 : 5))
        let settings = settings()
        let browser = BrowserLayoutPageEngine(resource: resource, settings: settings, mode: .browserAuto)
        browser.usesViewportScrolling = true
        await browser.start(renderSize: size, bookId: UUID().uuidString)
        let engine = ReaderScrollEngine(pages: browser, renderSettings: settings)
        let controller = ReaderScrollViewController(engine: engine, axis: .vertical,
            sideInsets: .init(left: 12, right: 12), verticalInset: 20, backgroundColor: .white)
        controller.setInitialPosition(chapter: 2, charOffset: charOffset)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        window.rootViewController = controller
        window.layer.speed = animationSpeed
        window.makeKeyAndVisible()
        // The first layout pass starts the engine at chapter 2; its neighbours follow.
        controller.view.layoutIfNeeded()
        let collection = try #require(ScrollTestSupport.collectionView(in: controller.view))
        for await ranges in engine.$chapterRanges.values where Set(ranges.keys).isSuperset(of: endingShort ? [1, 2] : [1, 2, 3]) { break }
        await engine.waitForViewportIdle()
        return Reader(resource: resource, browser: browser, engine: engine, controller: controller,
                      collection: collection, window: window)
    }

    @Test("a chapter jumped to among chapters not downloaded stands alone at the top of the page, on 載入中")
    func jumpTargetIsAtTheTop() async throws {
        let reader = try await jumpToChapterNotDownloaded()
        defer { reader.close() }

        // Read before anything else is laid out: a row on its way through another is an animation
        // still running here.
        let moving = reader.collection.visibleCells.filter { !($0.layer.animationKeys() ?? []).isEmpty }
        #expect(moving.isEmpty, "no row slides through another when one is inserted before it")
        #expect(reader.shownPlaceholders() == [2], "the chapter before it was on top, all three titles on one page")
        #expect(abs(try #require(reader.top(ofChapter: 2))) <= 1)
        #expect(reader.controller.screenPagination(forChapter: 2)?.displayPageCount == 1)
        #expect(reader.controller.positionForPersistence() == CoreTextReadingPosition(spineIndex: 2, charOffset: 0))
    }

    @Test("the text of the chapter jumped to, or of the one before it first, arrives with the reader at its start",
          arguments: [[2, 1, 3], [1, 2, 3], [3, 1, 2]])
    func arrivingTextKeepsTheJumpTarget(order: [Int]) async throws {
        let reader = try await jumpToChapterNotDownloaded()
        defer { reader.close() }
        for spine in order {
            #expect(await reader.arrive(spine))
            #expect(abs(try #require(reader.top(ofChapter: 2))) <= 1, "after chapter \(spine) of \(order)")
        }
        #expect(reader.shownPlaceholders().isEmpty, "no 載入中 is left over the text")
        #expect(reader.controller.positionForPersistence()?.spineIndex == 2)
    }

    /// A recording of 3.0.4 (207): the text came in, and the placeholder's title and 載入中 stayed
    /// drawn over it for good (FB-399).
    @Test("text arriving right after the 載入中 rows went in leaves none of them drawn over it",
          arguments: [[2], [1, 2], [2, 1]], [Float(1), 0.1])
    func noPlaceholderStaysOverTheText(order: [Int], animationSpeed: Float) async throws {
        let reader = try await jumpToChapterNotDownloaded(animationSpeed: animationSpeed)
        defer { reader.close() }
        for spine in order {
            #expect(await reader.arrive(spine))
        }
        // An animation still running is over at once at full speed; a row on its way out with it
        // has a second to go. One left over stays, as in the recording.
        reader.window.layer.speed = 1
        try await Task.sleep(for: .seconds(1))
        #expect(reader.strayPlaceholders().isEmpty)
        #expect(!reader.shownPlaceholders().contains(2))
        #expect(reader.collection.visibleCells.contains { ($0 as? BrowserScrollTileCell)?.currentTile?.chapter.spineIndex == 2 })
    }

    /// The page's own collection view while a finger is on it: UIKit has no way to put one there.
    private final class TouchedCollectionView: UICollectionView {
        override var isTracking: Bool { true }
    }

    @Test("text arriving under a finger on 載入中 still opens at the saved place, and the place is not lost",
          arguments: [[2], [1, 2], [3, 1, 2]])
    func arrivingTextUnderAFingerKeepsThePlace(order: [Int]) async throws {
        let place = Self.paragraphs.prefix(30).map { ("2之\($0)" as NSString).length }.reduce(0, +)
        let reader = try await jumpToChapterNotDownloaded(charOffset: place)
        defer { reader.close() }
        var committed: [CoreTextReadingPosition] = []
        reader.controller.onProgressCommit = { committed.append($0) }

        let untouched: AnyClass = try #require(object_getClass(reader.collection))
        object_setClass(reader.collection, TouchedCollectionView.self)
        reader.controller.scrollViewWillBeginDragging(reader.collection)
        reader.collection.contentOffset.y += 40
        reader.collection.layoutIfNeeded()
        for spine in order { #expect(await reader.arrive(spine)) }
        object_setClass(reader.collection, untouched)
        reader.controller.scrollViewDidEndDragging(reader.collection, willDecelerate: false)

        let saved = try #require(committed.last)
        #expect(saved.spineIndex == 2)
        #expect(abs(saved.charOffset - place) < 2 * (Self.paragraphs[30] as NSString).length,
                "saved \(saved.charOffset), asked for \(place)")
    }

    @Test("the book's last few lines stay on screen and are the saved place, whichever text arrives first",
          arguments: [[2, 1], [1, 2]])
    func shortLastChapterStaysOnScreen(order: [Int]) async throws {
        let reader = try await jumpToChapterNotDownloaded(endingShort: true)
        defer { reader.close() }
        for spine in order {
            #expect(await reader.arrive(spine))
            let row = try #require(reader.engine.chapterRanges[2]?.first)
            let frame = try #require(reader.collection.layoutAttributesForItem(at: IndexPath(item: row, section: 0))?.frame)
            #expect(reader.collection.bounds.intersects(frame), "after chapter \(spine) of \(order)")
            #expect(reader.controller.positionForPersistence() == CoreTextReadingPosition(spineIndex: 2, charOffset: 0))
        }
    }

    @Test("a reader who scrolled back from the last few lines onto 載入中 stays in that chapter when its text arrives")
    func scrolledBackFromAShortLastChapter() async throws {
        let reader = try await jumpToChapterNotDownloaded(endingShort: true)
        defer { reader.close() }
        #expect(await reader.arrive(2))
        reader.controller.scrollViewWillBeginDragging(reader.collection)
        reader.collection.contentOffset.y += try #require(reader.top(ofChapter: 1))
        reader.collection.layoutIfNeeded()
        reader.controller.scrollViewDidEndDragging(reader.collection, willDecelerate: false)
        #expect(await reader.arrive(1))
        #expect(abs(try #require(reader.top(ofChapter: 1))) <= 1)
        #expect(reader.controller.positionForPersistence()?.spineIndex == 1)
    }

    @Test("a reader who scrolled onto the next chapter's 載入中 is at that chapter, and stays when its text arrives")
    func scrolledOntoAPlaceholder() async throws {
        let reader = try await jumpToChapterNotDownloaded()
        defer { reader.close() }
        #expect(await reader.arrive(2))
        #expect(reader.engine.placeholder(ofChapter: 3) == .loading)
        var committed: [CoreTextReadingPosition] = []
        reader.controller.onProgressCommit = { committed.append($0) }

        reader.controller.scrollViewWillBeginDragging(reader.collection)
        reader.collection.contentOffset.y += try #require(reader.top(ofChapter: 3))
        await reader.engine.waitForViewportIdle()
        reader.collection.contentOffset.y += try #require(reader.top(ofChapter: 3))
        reader.collection.layoutIfNeeded()
        reader.controller.scrollViewDidEndDragging(reader.collection, willDecelerate: false)
        #expect(committed.last == CoreTextReadingPosition(spineIndex: 3, charOffset: 0))

        #expect(await reader.arrive(3))
        #expect(abs(try #require(reader.top(ofChapter: 3))) <= 1, "the reader was taken back to chapter 2")
        #expect(reader.shownPlaceholders().isEmpty)
    }

    @Test("a placeholder is a screen long along the scroll axis, its text at the row's start",
          arguments: [ReaderWritingMode.horizontal, .verticalRTL])
    func placeholderIsAScreenLong(mode: ReaderWritingMode) {
        var settings = settings()
        settings.writingMode = mode
        for kind in [ReaderScrollEngine.ChapterPlaceholder.loading, .failed] {
            let row = ScrollChapterPlaceholder(chapterIndex: 0, kind: kind, title: "第一章", settings: settings,
                                               contentWidth: 300, minimumExtent: 700)
            #expect(row.size == (mode.isVertical ? CGSize(width: 700, height: 300) : CGSize(width: 300, height: 700)))
        }
    }
}
