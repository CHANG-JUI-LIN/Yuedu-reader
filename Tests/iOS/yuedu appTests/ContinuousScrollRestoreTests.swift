import Testing
import UIKit
@testable import yuedu_app

/// A reading place in scroll mode survives a save to disk and a cold reopen, a chapter's leading
/// spacing, and the chapter before arriving above it: TXT, Markdown and online books, all laid
/// out by the browser engine.
@Suite(.serialized)
@MainActor
struct ContinuousScrollRestoreTests {
    enum Source: String, CaseIterable { case txt, markdown, onlineText, onlineHTML }

    private func engine(_ source: Source) async -> (scroll: CoreTextScrollEngine, browser: BrowserLayoutPageEngine) {
        // Short paragraphs deliberately end before the horizontal centre of the
        // viewport. Selection hit-testing is not a reading-position resolver.
        let body = (0..<(source == .markdown ? 900 : 240)).map { "短句\($0)。" }.joined(separator: "\n\n")
        let settings = EPUBTestFixtures.renderSettings()
        let size = Self.windowSize
        switch source {
        case .txt:
            let text = "第1章 起始\n" + body + "\n第2章 繼續\n" + body
            let mapped = TXTMappedTextFile(data: Data(text.utf8), encoding: .utf8)
            let adapter = TXTBrowserLayoutResourceAdapter(chapters: TXTBookChapters(mappedTextFile: mapped,
                chapterIndexes: TXTChapterParser.parseMappedChapterIndexes(mapped, bookTitle: "Restore")))
            let engines = await ScrollTestSupport.engines(adapter, settings: settings, renderSize: size)
            adapter.settings = { [weak browser = engines.browser] in browser?.renderSettings }
            return engines
        case .markdown:
            let adapter = MarkdownBrowserLayoutResourceAdapter(sections: MarkdownSectionParser.sections(
                from: "# 起始\n\n" + body + "\n\n# 繼續\n\n" + body, fallbackTitle: "Restore"))
            let engines = await ScrollTestSupport.engines(adapter, settings: settings, renderSize: size)
            adapter.settings = { [weak browser = engines.browser] in browser?.renderSettings }
            return engines
        case .onlineText, .onlineHTML:
            let payloads = (0..<2).map { index in
                ChapterContentPayload(index: index, title: "章節\(index)", plainText: body,
                    body: source == .onlineText ? .plainText(body)
                        : .html(body.components(separatedBy: "\n\n").map { "<p>\($0)</p>" }.joined()),
                    sourceHref: "https://example.invalid/chapter/\(index)")
            }
            let adapter = OnlineBrowserLayoutResourceAdapter(provider: RestoreContentProvider(payloads: payloads),
                                                             rules: { _ in [] })
            let engines = await ScrollTestSupport.engines(adapter, settings: settings, renderSize: size)
            adapter.settings = { [weak browser = engines.browser] in browser?.renderSettings }
            return engines
        }
    }

    private static var windowSize: CGSize {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.coordinateSpace.bounds.size
            ?? CGSize(width: 390, height: 844)
    }

    private func mount(_ engine: CoreTextScrollEngine, position: CoreTextReadingPosition) throws
        -> (UIWindow, CoreTextCollectionScrollViewController, UICollectionView) {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let controller = CoreTextCollectionScrollViewController(engine: engine, axis: .vertical,
            sideInsets: .init(left: 12, right: 12), verticalInset: 20, backgroundColor: .white)
        controller.setInitialPosition(chapter: position.spineIndex, charOffset: position.charOffset)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.layoutIfNeeded()
        let collection = try #require(controller.view.subviews.compactMap { $0 as? UICollectionView }.first)
        collection.layoutIfNeeded()
        return (window, controller, collection)
    }

    /// The start of the chapter's ninth line.
    private func ninthLine(of engine: CoreTextScrollEngine, chapter spine: Int) async throws -> Int {
        await engine.waitForViewportIdle()
        let chapter = try #require(engine.browserChapter(at: spine), "the browser engine lays the chapter out")
        let starts = ScrollTestSupport.lineStarts(of: chapter, width: engine.contentWidth)
        return try #require(starts.dropFirst(8).first)
    }

    /// Where the line showing `offset` stands in `coordinateSpace`.
    private func lineY(_ offset: Int, chapter spine: Int, engine: CoreTextScrollEngine,
                       collection: UICollectionView, in coordinateSpace: UIView) throws -> CGFloat {
        let row = try #require(engine.chunkIndex(forChapter: spine, charOffset: offset))
        let cell = try #require(collection.cellForItem(at: IndexPath(item: row, section: 0)) as? BrowserScrollTileCell)
        let chapter = try #require(engine.browserChapter(at: spine))
        let local = chapter.documentY(for: offset) - cell.renderingDocumentRect.minY
        return cell.interactiveView.convert(CGPoint(x: 0, y: local), to: coordinateSpace).y
    }

    @Test(arguments: Source.allCases)
    func shortLineProgressSurvivesDiskSaveAndColdReopen(source: Source) async throws {
        let width = Self.windowSize.width - 24
        let (first, firstBrowser) = await engine(source)
        defer { firstBrowser.cancelPendingWork() }
        let spine = source == .markdown ? 1 : 0
        await first.start(initialChapter: spine, contentWidth: width, viewportExtent: Self.windowSize.height,
                          loadAdjacentChapters: false)
        let target = CoreTextReadingPosition(spineIndex: spine, charOffset: try await ninthLine(of: first, chapter: spine))
        #expect(target.charOffset > 0)
        let (window, controller, collection) = try mount(first, position: target)
        defer { window.isHidden = true; window.rootViewController = nil }
        await first.waitForViewportIdle()
        collection.layoutIfNeeded()
        var saved: CoreTextReadingPosition?
        controller.onProgressCommit = { saved = $0 }
        controller.scrollViewDidEndDragging(collection, willDecelerate: false)
        #expect(saved == target, "\(source): a short line must not save the tile start")

        let bookID = "scroll-restore-test-" + UUID().uuidString
        let path = StorageLocations.readingPosition.appendingPathComponent(bookID + ".json")
        defer { try? FileManager.default.removeItem(at: path) }
        await JSONFileReadingPositionStore().save(try #require(saved), for: bookID)
        window.isHidden = true
        window.rootViewController = nil
        let reopened = try #require(JSONFileReadingPositionStore().loadSync(for: bookID))
        let (second, secondBrowser) = await engine(source)
        defer { secondBrowser.cancelPendingWork() }
        await second.start(initialChapter: reopened.spineIndex, contentWidth: width,
                           viewportExtent: Self.windowSize.height, loadAdjacentChapters: false)
        let (nextWindow, nextController, nextCollection) = try mount(second, position: reopened)
        defer { nextWindow.isHidden = true; nextWindow.rootViewController = nil }
        await second.waitForViewportIdle()
        nextCollection.layoutIfNeeded()
        var resaved: CoreTextReadingPosition?
        nextController.onProgressCommit = { resaved = $0 }
        nextController.scrollViewDidEndDragging(nextCollection, willDecelerate: false)
        #expect(resaved == target, "\(source): rebuilding the engine and viewport must preserve the saved line")
    }

    /// FB-159: at 80–120 s/頁 one frame of 自動閱讀 is a fraction of a pixel. The scroll view
    /// rounds that away, and reading "the offset did not grow" as "the content ended" quit the
    /// mode on its second frame — every time it was entered again, at the speed it had saved.
    @Test("自動閱讀 at its slowest speed accumulates sub-pixel frames instead of ending (FB-159)")
    func slowAutoReadAccumulatesSubPixelFrames() async throws {
        let (engine, browser) = await engine(.txt)
        defer { browser.cancelPendingWork() }
        await engine.start(initialChapter: 0, contentWidth: Self.windowSize.width - 24,
                           viewportExtent: Self.windowSize.height, loadAdjacentChapters: false)
        let (window, controller, collection) = try mount(engine, position: .chapterStart(0))
        defer { window.isHidden = true; window.rootViewController = nil }
        await engine.waitForViewportIdle()
        collection.layoutIfNeeded()
        let pixel = 1 / window.screen.scale
        // 120 s for one page at 120 Hz: AutoReadController's per-frame fraction times the viewport.
        let fraction = AutoReadController.fraction(ofPageIn: 1.0 / 120, secondsPerPage: 120)
        let step = controller.autoScrollViewportHeight * CGFloat(fraction)
        #expect(step < pixel / 2, "the case under test is a frame smaller than half a pixel")
        let start = collection.contentOffset.y
        let frames = 600
        var stoppedAt: Int?
        for frame in 0..<frames {
            if !controller.autoScroll(by: step) { stoppedAt = frame; break }
        }
        #expect(stoppedAt == nil, "mid-chapter, 自動閱讀 ended at frame \(stoppedAt ?? -1)")
        let moved = collection.contentOffset.y - start
        #expect(abs(moved - step * CGFloat(frames)) <= pixel + 0.001,
                "\(frames) frames of \(step)pt moved \(moved)pt")
    }

    @Test(arguments: Source.allCases)
    func restoreIncludesChapterLeadingSpacing(source: Source) async throws {
        let (engine, browser) = await engine(source)
        defer { browser.cancelPendingWork() }
        let width = Self.windowSize.width - 24
        await engine.start(initialChapter: 0, contentWidth: width, viewportExtent: Self.windowSize.height,
                           loadAdjacentChapters: false)
        await engine.start(initialChapter: 1, contentWidth: width, viewportExtent: Self.windowSize.height,
                           loadAdjacentChapters: false)
        let offset = try await ninthLine(of: engine, chapter: 1)
        let (window, _, collection) = try mount(engine, position: .init(spineIndex: 1, charOffset: offset))
        defer { window.isHidden = true; window.rootViewController = nil }
        await engine.waitForViewportIdle()
        collection.layoutIfNeeded()
        let actual = try lineY(offset, chapter: 1, engine: engine, collection: collection, in: collection)
        let requested = collection.contentOffset.y + collection.adjustedContentInset.top
        #expect(abs(actual - requested) <= 1 / window.screen.scale + 0.001,
                "\(source): restored line displaced by \(actual - requested)pt at a chapter boundary")
    }

    @Test(arguments: Source.allCases)
    func previousChapterArrivalPreservesTheLiveLineAndExitSnapshot(source: Source) async throws {
        let (engine, browser) = await engine(source)
        defer { browser.cancelPendingWork() }
        let width = Self.windowSize.width - 24
        await engine.start(initialChapter: 1, contentWidth: width, viewportExtent: Self.windowSize.height,
                           loadAdjacentChapters: false)
        let (window, controller, collection) = try mount(engine, position: .chapterStart(1))
        defer { window.isHidden = true; window.rootViewController = nil }
        // Nothing is awaited until the line is measured: opening at chapter 1's start already
        // asks for chapter 0, and it arrives at the first suspension, before the measurement.
        // Move without a scroll-end callback: the held checkpoint is still the
        // opening position when the previous chapter completes.
        collection.setContentOffset(CGPoint(x: 0, y: 431.25), animated: false)
        collection.layoutIfNeeded()
        let position = try #require(controller.positionForPersistence())
        #expect(position.spineIndex == 1)
        #expect(position.charOffset > 0)
        let before = try lineY(position.charOffset, chapter: 1, engine: engine, collection: collection, in: window)
        await engine.start(initialChapter: 0, contentWidth: width, viewportExtent: Self.windowSize.height,
                           loadAdjacentChapters: false)
        await engine.waitForViewportIdle()
        collection.layoutIfNeeded()
        let after = try lineY(position.charOffset, chapter: 1, engine: engine, collection: collection, in: window)
        #expect(abs(after - before) <= 1 / window.screen.scale + 0.001)
        #expect(controller.positionForPersistence() == position)
        #expect(controller.viewportCommitDiagnostics.insertions > 0)
        #expect(controller.viewportCommitDiagnostics.maximumScreenError <= 1 / window.screen.scale + 0.001)
    }
}

private struct RestoreContentProvider: BookContentProvider {
    let payloads: [ChapterContentPayload]
    var totalChapters: Int { payloads.count }
    func chapterTitle(at index: Int) -> String { payloads[index].title }
    func contentForChapter(index: Int) async throws -> ChapterContentPayload { payloads[index] }
}
