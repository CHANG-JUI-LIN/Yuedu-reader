import Combine
import Testing
import UIKit
import YueduCoreText
@testable import yuedu_app

/// The browser engine holds the chapter being read and two either side laid out, as the legacy
/// engine's `LayoutCache` did; reading on lets the others go, and one shown again is laid out again.
@Suite(.serialized)
@MainActor
struct BrowserChapterRetentionTests {
    private func makeEngine(chapterCount: Int) async -> (BrowserLayoutPageEngine, MockAttributedStringBuilder) {
        let settings = ReaderRenderSettings(
            theme: "paper", textColor: .black, backgroundColor: .white, fontSize: 17, lineHeightMultiple: 1.4,
            lineSpacing: 0, paragraphSpacing: 6, letterSpacing: 0, marginH: 12, marginV: 12, footerHeight: 24,
            contentInsets: UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12))
        let paragraph = String(repeating: "這一段話寫得很長，好讓每一章都排成好幾頁。", count: 12)
        let chapters = (0..<chapterCount).map { index in
            MockBrowserLayoutResource.Chapter(
                title: "第\(index)章", href: "c\(index).xhtml",
                html: "<html><body>" + String(repeating: "<p>第\(index)章：\(paragraph)</p>", count: 4) + "</body></html>",
                css: [])
        }
        let builder = MockAttributedStringBuilder(texts: Array(repeating: "Legacy must not build this", count: chapterCount))
        let delegate = CoreTextPageEngine(attributedBuilder: builder, renderSettings: settings,
            offsetStore: CharOffsetStore(directoryURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("bl-retention-\(UUID().uuidString)")))
        let engine = BrowserLayoutPageEngine(resource: MockBrowserLayoutResource(chapters: chapters),
                                             delegate: delegate, settings: settings, mode: .browserAuto)
        await engine.start(renderSize: CGSize(width: 300, height: 400), bookId: UUID().uuidString)
        return (engine, builder)
    }

    private func held(_ engine: BrowserLayoutPageEngine, _ count: Int) -> [Int] {
        (0..<count).filter { engine.chapterText(forSpine: $0) != nil }
    }

    @Test("reading on lets go of chapters more than two away, and a chapter shown again is laid out again")
    func readingOnLetsDistantChaptersGo() async throws {
        let (engine, builder) = await makeEngine(chapterCount: 8)
        defer { engine.cancelPendingWork() }
        for spine in 0...6 {
            engine.updateReadingPosition(.chapterStart(spine))
            #expect(await engine.preloadChapter(at: spine).isReady)
        }
        #expect(held(engine, 8) == [4, 5, 6])
        #expect(engine.choice(for: 1) == nil, "a chapter let go is as one never laid out")
        #expect(engine.pageViewController(for: .chapterStart(1)) is PlaceholderPageViewController)

        // Pages are counted from what is held: the place being read resolves to its own page.
        let position = CoreTextReadingPosition(spineIndex: 6, charOffset: 40)
        let page = try #require(engine.pageIndex(for: position))
        #expect(engine.readingPosition(forPage: page)?.spineIndex == 6)

        // Going back: the chapter is laid out again, and the ones now far from it go.
        engine.updateReadingPosition(.chapterStart(1))
        #expect(await engine.preloadChapter(at: 1) == .laidOut)
        #expect(engine.chapterText(forSpine: 1)?.contains("第1章") == true)
        #expect(held(engine, 8) == [1])
        #expect(builder.buildCounts.isEmpty, "the legacy engine built \(builder.buildCounts)")
    }

    @Test("a jump keeps the chapter it lays out before the reader settles there")
    func jumpKeepsItsTarget() async throws {
        let (engine, _) = await makeEngine(chapterCount: 8)
        defer { engine.cancelPendingWork() }
        engine.updateReadingPosition(.chapterStart(0))
        #expect(await engine.preloadChapter(at: 0).isReady)
        #expect(await engine.preloadChapter(at: 1) == .laidOut)
        // The table of contents lays chapter 7 out while the reader is still on chapter 0.
        #expect(await engine.preloadChapter(at: 7) == .laidOut)
        #expect(held(engine, 8) == [0, 1, 7])
    }

    @Test("a jump shown before the reader settles keeps its chapter while its neighbours are laid out")
    func shownJumpSurvivesItsNeighbours() async throws {
        let (engine, _) = await makeEngine(chapterCount: 10)
        defer { engine.cancelPendingWork() }
        engine.updateReadingPosition(.chapterStart(0))
        #expect(await engine.preloadChapter(at: 8) == .laidOut)
        // The jump's page is on screen; the reader has not settled there yet.
        let page = try #require(engine.pageIndex(for: .chapterStart(8)))
        _ = engine.pageViewController(at: page)
        #expect(await engine.preloadChapter(at: 9) == .laidOut)
        #expect(await engine.preloadChapter(at: 7) == .laidOut)
        #expect(held(engine, 10) == [0, 7, 8, 9])
    }

    @Test("vertical scrolling reads on through chapters let go, never on the legacy engine",
          .timeLimit(.minutes(1)))
    func verticalScrollReadsOnThroughReleasedChapters() async throws {
        var settings = ReaderRenderSettings(
            theme: "paper", textColor: .black, backgroundColor: .white, fontSize: 17, lineHeightMultiple: 1.4,
            lineSpacing: 0, paragraphSpacing: 6, letterSpacing: 0, marginH: 12, marginV: 12, footerHeight: 24,
            contentInsets: UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12))
        settings.writingMode = .verticalRTL
        let chapters = (0..<8).map { index in
            MockBrowserLayoutResource.Chapter(
                title: "第\(index)章", href: "c\(index).xhtml",
                html: "<html><body><p>第\(index)章的內容。</p></body></html>",
                css: ["html { writing-mode: vertical-rl }"])
        }
        let builder = MockAttributedStringBuilder(texts: Array(repeating: "Legacy must not build this", count: 8))
        let delegate = CoreTextPageEngine(attributedBuilder: builder, renderSettings: settings,
            offsetStore: CharOffsetStore(directoryURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("bl-retention-\(UUID().uuidString)")))
        let pages = BrowserLayoutPageEngine(resource: MockBrowserLayoutResource(chapters: chapters),
                                            delegate: delegate, settings: settings, mode: .browserAuto)
        await pages.start(renderSize: CGSize(width: 300, height: 400), bookId: UUID().uuidString)
        defer { pages.cancelPendingWork() }
        let scroll = CoreTextScrollEngine(builder: builder, renderSettings: settings)
        scroll.browserAutoEngine = pages
        await scroll.start(initialChapter: 0, contentWidth: 400, viewportExtent: 300, loadAdjacentChapters: false)
        for spine in 1...6 {
            // As the reader scrolls on: the place settles, the next chapter is appended.
            pages.updateReadingPosition(.chapterStart(spine - 1))
            scroll.ensureChapterAhead(of: spine - 1)
            for await items in scroll.$chunks.values where items.contains(where: { $0.chapterIndex == spine }) { break }
        }
        pages.updateReadingPosition(.chapterStart(6))
        #expect(await pages.preloadChapter(at: 7).isReady)
        // The page layouts behind the scroll layouts (`chapterText` reads the scroll layout first).
        #expect((0...3).allSatisfy { !pages.chapterIsLaidOut($0) }, "the page engine let them go")
        for spine in 0...6 {
            #expect(scroll.chapterText(forSpine: spine)?.contains("第\(spine)章") == true, "chapter \(spine)")
        }
        #expect(builder.buildCounts.isEmpty, "the legacy engine built \(builder.buildCounts)")
    }
}
