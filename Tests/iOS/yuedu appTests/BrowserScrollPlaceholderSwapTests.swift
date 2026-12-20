import Testing
import UIKit
import YueduCoreText
@testable import yuedu_app

/// An online chapter not downloaded yet stands in scroll mode on its 載入中 placeholder, a
/// legacy chunk. When its content arrives the browser engine's tiles take its place. Their first
/// row had the placeholder's identity (chapter, row 0), so the geometry commit kept the
/// placeholder's cell: the text was painted over it, and VoiceOver read 載入中. And the reader,
/// sent to a place inside the chapter, was left at the top of the chapter that arrived first.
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
        let builder = MockAttributedStringBuilder(texts: ["Legacy must not build this", "Legacy must not build this"])
        let delegate = CoreTextPageEngine(attributedBuilder: builder, renderSettings: settings,
            offsetStore: CharOffsetStore(directoryURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("scroll-swap-\(UUID().uuidString)")))
        let browser = BrowserLayoutPageEngine(resource: resource, delegate: delegate, settings: settings, mode: .browserAuto)
        browser.usesViewportScrolling = true
        await browser.start(renderSize: size, bookId: UUID().uuidString)
        defer { browser.cancelPendingWork() }
        let engine = CoreTextScrollEngine(builder: builder, renderSettings: settings)
        engine.browserAutoEngine = browser
        await engine.start(initialChapter: 1, contentWidth: size.width - 24, imageContentWidth: size.width - 24,
                           viewportExtent: size.height, loadAdjacentChapters: false)
        #expect(engine.placeholder(ofChapter: 1) == .loading)

        // The place: paragraph 30's start, past several screens of the chapter.
        let place = Self.paragraphs.prefix(30).map { ($0 as NSString).length }.reduce(0, +)
        let controller = CoreTextCollectionScrollViewController(engine: engine, axis: .vertical,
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
        #expect(collection.visibleCells.contains { $0 is CoreTextChunkCollectionCell }, "the placeholder is on screen")

        resource.pendingChapterHTML = []
        #expect(await engine.retryChapterIfNeeded(1))
        await engine.waitForViewportIdle()
        controller.view.layoutIfNeeded()
        collection.layoutIfNeeded()

        #expect(engine.placeholder(ofChapter: 1) == nil)
        let cells = collection.visibleCells
        #expect(!cells.contains { $0 is CoreTextChunkCollectionCell },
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
}
