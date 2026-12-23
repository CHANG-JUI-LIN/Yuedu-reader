@testable import YueduCoreText
import CoreText
import Testing
import UIKit
@testable import yuedu_app

@Suite("CoreText scroll reader", .serialized)
struct ReaderScrollTests {

    @Test("scroll axis exposes vertical and horizontal RTL modes")
    func scrollAxisCasesExist() {
        #expect(ReaderScrollAxis.vertical.isHorizontalRTL == false)
        #expect(ReaderScrollAxis.horizontalRTL.isHorizontalRTL == true)
    }

    @Test("reader theme UIKit colors are opaque for CoreText")
    @MainActor
    func readerThemeUIKitColorsAreOpaque() {
        for theme in ReaderTheme.allCases {
            #expect(Self.alpha(of: theme.uiTextColor) == 1)
            #expect(Self.alpha(of: theme.uiBackgroundColor) == 1)
        }
    }

    @Test("reader theme uses WeChat reader day and night palette")
    func readerThemeUsesWeChatReaderPalette() {
        #expect(Self.bytes(of: ReaderTheme.white.uiBackgroundColor) == [244, 245, 247, 255])
        #expect(Self.bytes(of: ReaderTheme.white.uiBarColor) == [255, 255, 255, 255])
        #expect(Self.bytes(of: ReaderTheme.white.uiAccentColor) == [56, 151, 241, 255])
        #expect(Self.bytes(of: ReaderTheme.night.uiBackgroundColor) == [0, 0, 0, 255])
        #expect(Self.bytes(of: ReaderTheme.night.uiBarColor) == [26, 26, 26, 255])
        #expect(Self.bytes(of: ReaderTheme.night.uiAccentColor) == [56, 151, 241, 255])
    }

    @Test("night mode overrides custom reader colors and light mode restores them")
    @MainActor
    func nightModeTemporarilyOverridesCustomReaderColors() {
        let previousPreset = AppearanceThemePreset.activeReaderTheme
        defer { AppearanceThemePreset.activeReaderTheme = previousPreset }
        AppearanceThemePreset.activeReaderTheme = AppearanceThemePreset.preset(
            from: AppearanceCustomTheme(
                name: "Custom Reader",
                backgroundHex: 0x123456,
                textHex: 0x654321,
                barHex: 0x234567,
                accentHex: 0x345678,
                dialogueHex: 0x456789
            )
        )

        #expect(Self.bytes(of: ReaderTheme.white.uiBackgroundColor) == [18, 52, 86, 255])
        #expect(Self.bytes(of: ReaderTheme.night.uiBackgroundColor) == [0, 0, 0, 255])
        #expect(Self.bytes(of: ReaderTheme.night.uiTextColor) == [217, 217, 217, 255])
        #expect(Self.bytes(of: ReaderTheme.night.uiBarColor) == [26, 26, 26, 255])
        #expect(Self.bytes(of: ReaderTheme.white.uiBackgroundColor) == [18, 52, 86, 255])
    }

    @Test("collection scroll controller is available for vertical scroll")
    @MainActor
    func collectionScrollControllerInitializes() async {
        let (engine, pages) = await Self.engines(["Hello"], settings: Self.renderSettings)
        defer { pages.cancelPendingWork() }

        let controller = ReaderScrollViewController(
            engine: engine,
            axis: .vertical,
            sideInsets: .init(left: 12, right: 12),
            verticalInset: 20,
            backgroundColor: .white
        )

        #expect(controller.scrollAxis == .vertical)
    }

    @Test("collection scroll controller supports horizontal RTL scroll")
    @MainActor
    func collectionScrollControllerInitializesHorizontalRTL() async {
        let settings = Self.makeRenderSettings(writingMode: .verticalRTL)
        let (engine, pages) = await Self.engines(["直排測試內容"], settings: settings)
        defer { pages.cancelPendingWork() }

        let controller = ReaderScrollViewController(
            engine: engine,
            axis: .horizontalRTL,
            sideInsets: .init(left: 12, right: 12),
            verticalInset: 20,
            backgroundColor: .white
        )

        #expect(controller.scrollAxis == .horizontalRTL)
    }

    @Test("a theme change swaps the colors and keeps every other render setting")
    @MainActor
    func themeChangeKeepsNonColorRenderSettings() async {
        var settings = Self.makeRenderSettings()
        settings.dialogueBubbleStyle.isEnabled.toggle()
        settings.textConversion = .toTraditional
        settings.translation = ReaderTranslationPresentation(mode: .bilingual)
        settings.bookID = UUID()
        settings.bottomJustify = true
        settings.displayScale = 3
        let (engine, pages) = await Self.engines(["主題切換"], settings: settings)
        defer { pages.cancelPendingWork() }

        engine.applyThemeChange(textColor: .white, backgroundColor: .black)

        var expected = settings
        expected.textColor = .white
        expected.backgroundColor = .black
        #expect(engine.renderSettings == expected)
    }

    @Test("vertical RTL scroll keeps a visible chapter boundary gap")
    @MainActor
    func verticalRTLScrollKeepsVisibleChapterBoundaryGap() async throws {
        let settings = Self.makeRenderSettings(writingMode: .verticalRTL)
        let (engine, pages) = await Self.engines(["短章節。", "第二章節。"], settings: settings)
        defer { pages.cancelPendingWork() }
        let controller = ReaderScrollViewController(
            engine: engine,
            axis: .horizontalRTL,
            sideInsets: .init(left: 24, right: 24),
            verticalInset: 60,
            backgroundColor: .white
        )
        controller.setInitialPosition(chapter: 0, charOffset: 0)

        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()

        let collectionView = try #require(Self.firstCollectionView(in: controller.view))
        for _ in 0..<50 where engine.chapterRanges[1] == nil || collectionView.numberOfItems(inSection: 0) < 2 {
            try await Task.sleep(nanoseconds: 10_000_000)
            controller.view.layoutIfNeeded()
        }
        controller.view.layoutIfNeeded()

        let row = try #require(engine.chapterRanges[1]?.first)
        let secondChunk = engine.chunks[row]
        let secondFrame = try #require(collectionView.layoutAttributesForItem(
            at: IndexPath(item: row, section: 0)
        )?.frame)
        #expect(secondFrame.width - secondChunk.width >= 72)
        window.isHidden = true
    }

    @Test("horizontal RTL scroll starts at the mirrored leading edge")
    @MainActor
    func horizontalRTLInitialScrollStartsAtMirroredLeadingEdge() async throws {
        let settings = Self.makeRenderSettings(writingMode: .verticalRTL)
        let (engine, pages) = await Self.engines([Self.longVerticalChapter], settings: settings)
        defer { pages.cancelPendingWork() }
        let controller = ReaderScrollViewController(
            engine: engine,
            axis: .horizontalRTL,
            sideInsets: .init(left: 12, right: 12),
            verticalInset: 20,
            backgroundColor: .white
        )
        controller.setInitialPosition(chapter: 0, charOffset: 0)

        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()

        // Bounded: a 160-paragraph chapter takes over a second to slice on an iOS 17 simulator,
        // where a fixed half second ran out before the first chunk existed.
        for _ in 0..<500 where !engine.isReady || controller.positionForPersistence() == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
            controller.view.layoutIfNeeded()
        }

        let collectionView = try #require(Self.firstCollectionView(in: controller.view))
        #expect(engine.isReady)
        #expect(collectionView.contentSize.width > collectionView.bounds.width)
        let minOffsetX = -collectionView.adjustedContentInset.left
        let maxOffsetX = max(minOffsetX, collectionView.contentSize.width - collectionView.bounds.width + collectionView.adjustedContentInset.right)
        #expect(collectionView.contentOffset.x >= minOffsetX - 0.5)
        #expect(collectionView.contentOffset.x <= maxOffsetX + 0.5)
        window.isHidden = true
    }

    /// What the reader sees, not where the offset is: the test above passed while a TXT chapter
    /// opened at 0% on its *last* columns (2026-10-15). Both chapter shapes: one narrower than the
    /// screen, which still starts against the right-hand margin, and one spanning several tiles.
    @Test("horizontal RTL scroll opens on the chapter's first column, and says so",
          arguments: [false, true])
    @MainActor
    func horizontalRTLOpensOnFirstColumn(longChapter: Bool) async throws {
        let settings = Self.makeRenderSettings(writingMode: .verticalRTL)
        let inset: CGFloat = 24
        let reader = try await Self.openVertical([longChapter ? Self.longVerticalChapter : Self.shortVerticalChapter],
                                                 at: 0, sides: .init(left: inset, right: inset))
        defer { reader.close() }
        let collectionView = reader.collectionView
        if longChapter { #expect(collectionView.contentSize.width > collectionView.bounds.width) }

        let first = try Self.column(holding: 0, in: reader)
        let geometry = "offset=\(collectionView.contentOffset.x) content=\(collectionView.contentSize.width) column=\(first.range)"
        // The first column sits against the right-hand margin: on screen, and within a couple
        // of column widths of where the text begins.
        #expect(first.rightEdge <= reader.window.bounds.width - inset + 1, "\(first.rightEdge) \(geometry)")
        #expect(first.rightEdge >= reader.window.bounds.width - inset - 2 * settings.fontSize, "\(first.rightEdge) \(geometry)")

        // And what gets saved is that column, not the one at the far edge of the screen.
        let saved = try #require(reader.controller.positionForPersistence())
        #expect(saved.charOffset < NSMaxRange(first.range), "saved \(saved.charOffset) \(geometry)")
    }

    /// A later chapter's first chunk carries the gap that parts it from the chapter before, on its
    /// right — before its text. Opening at that chapter's start steps past the gap.
    @Test("horizontal RTL restore to a later chapter lands on its first column, past the gap")
    @MainActor
    func horizontalRTLRestoreToLaterChapterSkipsTheGap() async throws {
        let settings = Self.makeRenderSettings(writingMode: .verticalRTL)
        let inset: CGFloat = 24
        // Until the chapter before has loaded in front — only then is there a gap to step past —
        // and the restore that follows the insertion has run: it waits for the batch update to
        // finish, and until then the unchanged offset shows the inserted chapter.
        let reader = try await Self.openVertical([Self.shortVerticalChapter, Self.shortVerticalChapter],
                                                 at: 0, chapter: 1, sides: .init(left: inset, right: inset)) {
            $0.engine.chapterRanges[0] != nil && $0.controller.positionForPersistence()?.spineIndex == 1
        }
        defer { reader.close() }
        try #require(reader.engine.chapterRanges[0] != nil)
        let row = try #require(reader.engine.chapterRanges[1]?.first)
        #expect(row > 0)

        let first = try Self.column(holding: 0, chapter: 1, in: reader)
        let geometry = "offset=\(reader.collectionView.contentOffset.x) row=\(row) column=\(first.range)"
        #expect(first.rightEdge <= reader.window.bounds.width - inset + 1, "\(first.rightEdge) \(geometry)")
        #expect(first.rightEdge >= reader.window.bounds.width - inset - 2 * settings.fontSize, "\(first.rightEdge) \(geometry)")

        let saved = try #require(reader.controller.positionForPersistence())
        #expect(saved.spineIndex == 1, "\(geometry)")
        #expect(saved.charOffset < NSMaxRange(first.range), "saved \(saved.charOffset) \(geometry)")
    }

    /// 下一章 and the table of contents re-slice at the chapter's start: it is shown alone, and the
    /// chapters either side of it arrive afterwards, one of them in front of it. UIKit carries the
    /// cell showing its first chunk across that insertion without binding it again — bound as the
    /// first item, with no gap ahead of it, it drew the chapter a gap's width right of the margin,
    /// the title cut off by the screen's edge (2026-10-16).
    @Test("horizontal RTL jump to the next chapter lands on its first column")
    @MainActor
    func horizontalRTLJumpToNextChapterLandsOnItsFirstColumn() async throws {
        let inset: CGFloat = 24
        let fontSize = Self.makeRenderSettings(writingMode: .verticalRTL).fontSize
        // Mid-chapter, as 下一章 is usually pressed: the jump moves the offset, and moving it is
        // what asks for the chapters either side.
        let reader = try await Self.openVertical(
            [Self.longVerticalChapter, Self.longVerticalChapter, Self.longVerticalChapter], at: 1000,
            sides: .init(left: inset, right: inset)
        )
        defer { reader.close() }

        reader.controller.requestReslice(at: 1)
        // Bounded: both neighbours lay out in the background.
        for _ in 0..<1000 where reader.engine.chapterRanges[0] == nil || reader.engine.chapterRanges[2] == nil
            || reader.controller.positionForPersistence()?.spineIndex != 1 {
            try await Task.sleep(nanoseconds: 10_000_000)
            reader.controller.view.layoutIfNeeded()
        }
        let row = try #require(reader.engine.chapterRanges[1]?.first)
        #expect(row > 0)
        let first = try Self.column(holding: 0, chapter: 1, in: reader)
        let geometry = "offset=\(reader.collectionView.contentOffset.x) row=\(row) column=\(first.range)"
        #expect(first.rightEdge <= reader.window.bounds.width - inset + 1, "\(first.rightEdge) \(geometry)")
        #expect(first.rightEdge >= reader.window.bounds.width - inset - 2 * fontSize, "\(first.rightEdge) \(geometry)")

        let saved = try #require(reader.controller.positionForPersistence())
        #expect(saved.spineIndex == 1, "\(geometry)")
        #expect(saved.charOffset < NSMaxRange(first.range), "saved \(saved.charOffset) \(geometry)")
    }

    /// A folded iPhone Duo has its status bar down the right side only, so the two margins
    /// differ. Vertical writing starts at the right-hand one: at the chapter's start, where the
    /// collection's own content inset holds it and UIKit mirrors that inset, and when reopening
    /// mid-chapter, where the reading edge places it.
    @Test("horizontal RTL lines its columns up on the right-hand margin when the two margins differ")
    @MainActor
    func horizontalRTLUsesTheRightHandMarginWhenTheMarginsDiffer() async throws {
        let sides = ReaderSideInsets(left: 8, right: 70)
        let fontSize = Self.makeRenderSettings(writingMode: .verticalRTL).fontSize

        let start = try await Self.openVertical([Self.longVerticalChapter], at: 0, sides: sides)
        let margin = start.window.bounds.width - sides.right
        let first = try Self.column(holding: 0, in: start)
        #expect(first.rightEdge <= margin + 1 && first.rightEdge >= margin - 2 * fontSize,
                "first column \(first) offset=\(start.collectionView.contentOffset.x)")
        // A column near the middle of the chapter: clear of both ends of the chapter, so the
        // scroll range cannot be what holds it at the margin.
        let chapter = try #require(start.engine.browserChapter(at: 0))
        let width = chapter.document.contentWidth
        try #require(width > 3 * start.window.bounds.width, "content \(width)")
        let middle = try #require(Self.columns(of: chapter).min {
            abs($0.rect.rawValue.maxX - width / 2) < abs($1.rect.rawValue.maxX - width / 2)
        })
        let target = middle.sourceRange.location + 1
        start.close()

        let reader = try await Self.openVertical([Self.longVerticalChapter], at: target, sides: sides)
        defer { reader.close() }
        let column = try Self.column(holding: target, in: reader)
        #expect(abs(column.rightEdge - margin) <= 1,
                "column \(column) offset=\(reader.collectionView.contentOffset.x)")
    }

    /// The same folded iPhone Duo in horizontal writing: the text starts at the left margin and
    /// fills the width between the two.
    @Test("vertical scroll lays the text out between two different side margins")
    @MainActor
    func verticalScrollLaysOutBetweenDifferentSideMargins() async throws {
        let (engine, pages) = await Self.engines([Self.longChapter], settings: Self.makeRenderSettings(),
                                                 renderSize: CGSize(width: 466, height: 678))
        defer { pages.cancelPendingWork() }
        let sides = ReaderSideInsets(left: 8, right: 70)
        let controller = ReaderScrollViewController(
            engine: engine,
            axis: .vertical,
            sideInsets: sides,
            verticalInset: 20,
            backgroundColor: .white
        )
        controller.setInitialPosition(chapter: 0, charOffset: 0)
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 466, height: 678)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        for _ in 0..<500 where !engine.isReady || controller.positionForPersistence() == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
            controller.view.layoutIfNeeded()
        }

        let collectionView = try #require(Self.firstCollectionView(in: controller.view))
        let cell = try #require(
            collectionView.cellForItem(at: IndexPath(item: 0, section: 0)) as? BrowserScrollTileCell
        )
        let drawn = cell.interactiveView.convert(cell.interactiveView.bounds, to: window)
        #expect(engine.contentWidth == window.bounds.width - sides.left - sides.right)
        #expect(abs(drawn.minX - sides.left) <= 0.5, "\(drawn)")
        #expect(abs(drawn.maxX - (window.bounds.width - sides.right)) <= 0.5, "\(drawn)")
    }

    private struct VerticalReader {
        let controller: ReaderScrollViewController
        let engine: ReaderScrollEngine
        let pages: BrowserLayoutPageEngine
        let window: UIWindow
        let collectionView: UICollectionView

        @MainActor
        func close() {
            window.isHidden = true
            window.rootViewController = nil
            pages.cancelPendingWork()
        }
    }

    /// A vertical-writing reader of `chapters` on a phone-sized screen, opened at `charOffset` of
    /// `chapter`, once its restore has run and `until` holds.
    @MainActor
    private static func openVertical(_ chapters: [String], at charOffset: Int, chapter: Int = 0,
                                     sides: ReaderSideInsets,
                                     until: (VerticalReader) -> Bool = { _ in true }) async throws -> VerticalReader {
        let (engine, pages) = await engines(chapters, settings: makeRenderSettings(writingMode: .verticalRTL),
                                            renderSize: CGSize(width: 402, height: 874))
        let controller = ReaderScrollViewController(
            engine: engine,
            axis: .horizontalRTL,
            sideInsets: sides,
            verticalInset: 72,
            backgroundColor: .white
        )
        controller.bottomMargin = 32
        controller.setInitialPosition(chapter: chapter, charOffset: charOffset)
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        let collectionView = try #require(firstCollectionView(in: controller.view))
        let reader = VerticalReader(controller: controller, engine: engine, pages: pages, window: window,
                                    collectionView: collectionView)
        for _ in 0..<1000 where !engine.isReady || controller.positionForPersistence() == nil || !until(reader) {
            try await Task.sleep(nanoseconds: 10_000_000)
            controller.view.layoutIfNeeded()
        }
        return reader
    }

    /// The scroll engine and the browser engine laying out `chapters`, each line a paragraph;
    /// vertical writing settings lay them out vertical-rl.
    @MainActor
    private static func engines(_ chapters: [String], settings: ReaderRenderSettings,
                                renderSize: CGSize = CGSize(width: 390, height: 844))
        async -> (ReaderScrollEngine, BrowserLayoutPageEngine) {
        let css = settings.writingMode.isVertical ? ["html { writing-mode: vertical-rl }"] : []
        let resource = MockBrowserLayoutResource(chapters: chapters.enumerated().map { index, text in
            ScrollTestSupport.chapter("Chapter \(index)", text.components(separatedBy: "\n"), css: css,
                                      href: "chapter-\(index).xhtml")
        })
        let engines = await ScrollTestSupport.engines(resource, settings: settings, renderSize: renderSize)
        return (engines.scroll, engines.browser)
    }

    /// The text a chapter lays out, item by item, in reading order.
    @MainActor
    private static func columns(of chapter: BrowserScrollChapter) -> [DisplayTextItem] {
        chapter.document.displayList.items.compactMap { item -> DisplayTextItem? in
            guard case .text(let text) = item, text.sourceRange.length > 0, text.renderedTextOverride == nil else { return nil }
            return text
        }.sorted { $0.sourceRange.location < $1.sourceRange.location }
    }

    /// Where the column holding `charOffset` of `chapter` has its right edge on screen, and the
    /// text it lays out there.
    @MainActor
    private static func column(holding charOffset: Int, chapter spine: Int = 0,
                               in reader: VerticalReader) throws -> (rightEdge: CGFloat, range: NSRange) {
        let row = try #require(reader.engine.chunkIndex(forChapter: spine, charOffset: charOffset))
        let chapter = try #require(reader.engine.browserChapter(at: spine), "the browser engine lays the chapter out")
        let text = try #require(columns(of: chapter).first { NSLocationInRange(charOffset, $0.sourceRange) })
        let cell = try #require(
            reader.collectionView.cellForItem(at: IndexPath(item: row, section: 0)) as? BrowserScrollTileCell
        )
        let local = CGPoint(x: text.rect.rawValue.maxX - cell.renderingDocumentRect.minX, y: 0)
        return (cell.interactiveView.convert(local, to: reader.window).x, text.sourceRange)
    }

    @Test("collection scroll first load works before window attachment")
    @MainActor
    func collectionScrollFirstLoadBeforeWindowAttachmentDoesNotCrash() async throws {
        let (engine, pages) = await Self.engines([Self.longChapter], settings: Self.renderSettings)
        defer { pages.cancelPendingWork() }
        let controller = ReaderScrollViewController(
            engine: engine,
            axis: .vertical,
            sideInsets: .init(left: 12, right: 12),
            verticalInset: 20,
            backgroundColor: .white
        )

        controller.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        controller.setInitialPosition(chapter: 0, charOffset: 0)
        controller.loadViewIfNeeded()
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()

        for _ in 0..<50 where !engine.isReady {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        #expect(engine.isReady)
        #expect(!engine.chunks.isEmpty)
    }

    /// Entering scroll mode, SwiftUI hands the host its refresh before laying it out: the view is
    /// still the screen's size. In Split View that is another size than its own, and the first
    /// layout and the refresh retired each other's preparation without end.
    @Test("a refresh before the first layout pass lays the book out at the view's own size", .timeLimit(.minutes(1)))
    @MainActor
    func refreshBeforeTheFirstLayout() async throws {
        let (engine, pages) = await Self.engines([Self.longChapter], settings: Self.renderSettings)
        defer { pages.cancelPendingWork() }
        let controller = ReaderScrollViewController(
            engine: engine, axis: .vertical, sideInsets: .init(left: 12, right: 12), verticalInset: 20,
            backgroundColor: .white
        )
        controller.setInitialPosition(chapter: 0, charOffset: 0)
        controller.loadViewIfNeeded()
        try #require(controller.view.bounds.width > 300)
        let outcomes = AsyncStream<ReaderVisibleRefreshOutcome>.makeStream()
        controller.applyVisibleRefresh(.init(transactionID: 4, mode: .scroll,
                                             position: CoreTextReadingPosition(spineIndex: 0, charOffset: 40))) {
            outcomes.continuation.yield($1)
        }
        // SwiftUI may update the host again before the layout pass, with other margins.
        controller.update(axis: .vertical, sides: .init(left: 10, right: 10), vertical: 20)

        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 300, height: 500)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        controller.view.layoutIfNeeded()

        var outcome: ReaderVisibleRefreshOutcome?
        for await reported in outcomes.stream {
            outcome = reported
            break
        }
        #expect(outcome == .applied)
        #expect(engine.isReady)
        #expect(engine.contentWidth == CGFloat(280))
    }

    /// Back in scroll mode after the font changed in pages: the engine still holds the chapters it
    /// laid out before, and the first layout pass puts the reader on them. The refresh was reported
    /// applied by that, its relayout not begun, and a relayout that failed could not take it back.
    @Test("a refresh before the first layout pass waits for its own relayout, not the chapters the engine still held",
          .timeLimit(.minutes(1)), arguments: [true, false])
    @MainActor
    func refreshWaitsForItsOwnRelayout(succeeds: Bool) async throws {
        let resource = MockBrowserLayoutResource(chapters: [
            ScrollTestSupport.chapter("全文", (0..<60).map { "第\($0)段，捲動閱讀的內容。" }),
        ])
        let (engine, pages) = await ScrollTestSupport.engines(resource, settings: Self.renderSettings)
        defer { pages.cancelPendingWork() }
        await engine.start(initialChapter: 0, contentWidth: 200, viewportExtent: 500)
        try #require(engine.isReady && !engine.chunks.isEmpty)

        let controller = ReaderScrollViewController(
            engine: engine, axis: .vertical, sideInsets: .init(left: 10, right: 10), verticalInset: 20,
            backgroundColor: .white
        )
        controller.setInitialPosition(chapter: 0, charOffset: 0)
        controller.loadViewIfNeeded()
        if !succeeds {
            resource.onChapterHTMLRead = { [unowned pages] _ in pages.cancelPendingWork(cause: .readerTeardown) }
        }
        let outcomes = AsyncStream<ReaderVisibleRefreshOutcome>.makeStream()
        var reported: [ReaderVisibleRefreshOutcome] = []
        controller.applyVisibleRefresh(.init(transactionID: 7, mode: .scroll,
                                             position: CoreTextReadingPosition(spineIndex: 0, charOffset: 40))) {
            reported.append($1)
            outcomes.continuation.yield($1)
        }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 300, height: 500)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        controller.view.layoutIfNeeded()
        #expect(engine.contentWidth == CGFloat(200), "the relayout has not begun")
        #expect(reported.isEmpty)

        for await _ in outcomes.stream { break }
        #expect(reported == [succeeds ? .applied : .failed(.scrollLayoutUnavailable(0))])
        #expect(engine.contentWidth == CGFloat(succeeds ? 280 : 200))
        #expect(controller.lastAppliedRefreshTransactionID == (succeeds ? 7 : 0))
    }

    @Test("scroll controller applies a visible refresh commit")
    @MainActor
    func scrollControllerAppliesVisibleRefreshCommit() async throws {
        let (engine, pages) = await Self.engines([Self.longChapter], settings: Self.renderSettings)
        defer { pages.cancelPendingWork() }
        let controller = ReaderScrollViewController(
            engine: engine,
            axis: .vertical,
            sideInsets: .init(left: 12, right: 12),
            verticalInset: 20,
            backgroundColor: .white
        )
        controller.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        controller.setInitialPosition(chapter: 0, charOffset: 0)
        controller.loadViewIfNeeded()

        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()

        for _ in 0..<100 where !engine.isReady {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(engine.isReady)

        var appliedTransactionIDs: [UInt64] = []
        controller.applyVisibleRefresh(
            ReaderVisibleRefreshCommit(
                transactionID: 9,
                mode: .scroll,
                position: CoreTextReadingPosition(spineIndex: 0, charOffset: 40)
            )
        ) { transactionID, outcome in
            if outcome == .applied {
                appliedTransactionIDs.append(transactionID)
            }
        }

        for _ in 0..<100 where appliedTransactionIDs.isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        #expect(appliedTransactionIDs == [9])
        #expect(controller.lastAppliedRefreshTransactionID == 9)
        #expect(engine.isReady)
        window.isHidden = true
    }

    @Test("TXT first switch to scroll mode loads through renderer without crashing")
    @MainActor
    func txtFirstSwitchToScrollModeLoadsThroughRenderer() async throws {
        let renderer = EPUBPageRenderer()
        renderer.loadTXTBook(
            text: Self.longTXT,
            title: "TXT first scroll switch",
            bookIdentifier: "ReaderScrollTests-TXT-\(UUID().uuidString)",
            renderSize: Self.fixtureRenderSize,
            settings: Self.renderSettings
        )
        defer { renderer.engine?.cancelPendingWork(cause: .readerTeardown) }
        let engine = try #require(renderer.scrollEngine)
        let controller = ReaderScrollViewController(
            engine: engine,
            axis: .vertical,
            sideInsets: .init(left: 12, right: 12),
            verticalInset: 20,
            backgroundColor: .white
        )

        controller.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        controller.setInitialPosition(chapter: 0, charOffset: 0)
        controller.loadViewIfNeeded()
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()

        for _ in 0..<50 where !engine.isReady {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        #expect(engine.isReady)
        #expect(!engine.chunks.isEmpty)
    }

    @Test("scroll engine keeps old chunks visible while reslicing")
    @MainActor
    func scrollEngineKeepsOldChunksVisibleWhileReslicing() async throws {
        let (engine, pages) = await Self.engines([Self.longChapter], settings: Self.renderSettings)
        defer { pages.cancelPendingWork() }
        await engine.start(initialChapter: 0, contentWidth: 220)
        let oldCount = engine.chunks.count
        try #require(engine.isReady)
        try #require(oldCount > 0)

        let resliceTask = Task { await engine.reslice(restoreAt: 0, contentWidth: 220) }
        await Task.yield()

        #expect(engine.isReady)
        #expect(engine.chunks.count == oldCount)

        _ = await resliceTask.value
        #expect(engine.isReady)
        #expect(!engine.chunks.isEmpty)
    }

    @Test("scroll video media taps embed inline instead of presenting modal")
    @MainActor
    func scrollVideoMediaTapsEmbedInlineInsteadOfPresentingModal() async throws {
        let html = """
        <html><body>
        <video src="file:///tmp/yuedu-scroll-video-test.mp4" title="Inline video" style="width: 160px; height: 90px;"></video>
        <p>Text after video.</p>
        </body></html>
        """
        let resource = MockBrowserLayoutResource(chapters: [.init(title: "Video", href: "video.xhtml", html: html, css: [])])
        let (engine, pages) = await ScrollTestSupport.engines(resource, settings: Self.renderSettings,
                                                              renderSize: CGSize(width: 390, height: 844))
        defer { pages.cancelPendingWork() }
        let controller = ReaderScrollViewController(
            engine: engine,
            axis: .vertical,
            sideInsets: .init(left: 12, right: 12),
            verticalInset: 20,
            backgroundColor: .white
        )
        controller.setInitialPosition(chapter: 0, charOffset: 0)

        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()

        let collectionView = try #require(Self.firstCollectionView(in: controller.view))
        for _ in 0..<50 where engine.chunks.isEmpty || collectionView.numberOfItems(inSection: 0) == 0 {
            try await Task.sleep(nanoseconds: 10_000_000)
            controller.view.layoutIfNeeded()
        }
        controller.view.layoutIfNeeded()
        await engine.waitForViewportIdle()
        let chapter = try #require(engine.browserChapter(at: 0), "the browser engine lays the chapter out")
        let video = try #require(chapter.mediaAttachments.values.first { $0.kind == .video })
        controller.handleMediaTap(video)

        #expect(controller.presentedViewController == nil)
        #expect(controller.inlineVideoControllerCountForTesting == 1)
        EPUBVideoPlaybackManager.shared.stopAll()
        window.isHidden = true
    }

    private static let renderSettings = makeRenderSettings()
    private static let fixtureRenderSize = CGSize(width: 440, height: 956)

    @MainActor
    private static func firstCollectionView(in view: UIView) -> UICollectionView? {
        if let collectionView = view as? UICollectionView {
            return collectionView
        }
        for subview in view.subviews {
            if let collectionView = firstCollectionView(in: subview) {
                return collectionView
            }
        }
        return nil
    }

    private static func alpha(of color: UIColor) -> CGFloat {
        var alpha: CGFloat = 0
        color.getRed(nil, green: nil, blue: nil, alpha: &alpha)
        return alpha
    }

    private static func bytes(of color: UIColor) -> [Int] {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return [red, green, blue, alpha].map { Int(round($0 * 255)) }
    }

    private static func makeRenderSettings(writingMode: ReaderWritingMode = .horizontal) -> ReaderRenderSettings {
        ReaderRenderSettings(
            theme: "test",
            textColor: .black,
            backgroundColor: .white,
            fontSize: 18,
            lineHeightMultiple: 1.0,
            lineSpacing: 0,
            paragraphSpacing: 0,
            letterSpacing: 0,
            marginH: 0,
            marginV: 0,
            footerHeight: 0,
            contentInsets: .zero,
            writingMode: writingMode
        )
    }

    private static let longChapter = (0..<80)
        .map { "Paragraph \($0). A long English line for scroll chunk warmup and layout measurement." }
        .joined(separator: "\n")

    private static let longVerticalChapter = (0..<160)
        .map { _ in "直排測試文字，應該從右邊開始呈現，並且往左連續前進。" }
        .joined(separator: "\n")

    /// One chunk, but two screens wide: the shape of a short TXT chapter.
    private static let shortVerticalChapter = (0..<10)
        .map { "第\($0)段，直排從右邊開始。" }
        .joined(separator: "\n")

    private static let longTXT = (0..<160)
        .map { "TXT paragraph \($0). First scroll switch should slice and display this text without relying on an already attached collection view." }
        .joined(separator: "\n")
}
