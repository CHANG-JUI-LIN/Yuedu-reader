@testable import YueduCoreText
import os
import Testing
import UIKit
@testable import yuedu_app

/// Mock resource provider for engine tests.
@MainActor
final class MockBrowserLayoutResource: BrowserLayoutResourceProviding {
    struct Chapter {
        let title: String
        let href: String
        let html: String
        let css: [String]
    }

    var chapters: [Chapter]
    var failChapterHTML: Set<Int> = []
    /// Chapters whose content has not arrived (an online chapter not downloaded yet).
    var pendingChapterHTML: Set<Int> = []
    /// Called after each read is counted, before it answers: a test changes what later reads see.
    var onChapterHTMLRead: ((Int) -> Void)?
    /// Awaited after `onChapterHTMLRead`, before the read answers: a test holds a read in flight.
    /// The held read answers with what the resource had when it started.
    var holdChapterHTMLRead: ((Int) async -> Void)?
    /// Every `chapterHTML` call, by chapter: a settled failure must not be read again.
    var chapterHTMLReads: [Int: Int] = [:]
    /// Called for each picture a chapter asks for while it is being laid out.
    var onImageLoad: (() -> Void)?
    var failChapterCSS: Set<Int> = []
    var preparedFontRequests: [Set<BrowserFontRequest>] = []
    /// The chapters are the reader's own, as an online chapter is (`OnlineChapterHTML`).
    var preparesChapterText = false

    init(chapters: [Chapter]) {
        self.chapters = chapters
    }

    var chapterCount: Int { chapters.count }
    var progressBasis: BookReadingProgress.Basis = .chapterSizes
    func chapterDataSize(at index: Int) async -> Int { chapters[safe: index]?.html.utf8.count ?? 0 }
    func chapterTitle(at index: Int) -> String { chapters[safe: index]?.title ?? "" }
    func chapterSourceHref(at index: Int) -> String? { chapters[safe: index]?.href }
    func chapterHTML(at index: Int) async throws -> String {
        chapterHTMLReads[index, default: 0] += 1
        onChapterHTMLRead?(index)
        // What the read sees is taken when it starts: a held read answers with it.
        let fails = failChapterHTML.contains(index), pending = pendingChapterHTML.contains(index)
        let html = chapters[safe: index]?.html ?? ""
        await holdChapterHTMLRead?(index)
        if fails { throw MockError.failed }
        if pending { throw BrowserChapterContentPending(spineIndex: index) }
        return html
    }
    func cssFrontendInput(forChapter index: Int, html: String) async -> CSSFrontendInput {
        let css = failChapterCSS.contains(index) ? [] : (chapters[safe: index]?.css ?? [])
        return .currentCompatibility(html: html, cssTexts: css)
    }
    func prefetchImages(forChapter index: Int, html: String, renderWidth: CGFloat) async -> [String: UIImage] { [:] }
    func loadImage(forChapter index: Int, source: String, renderWidth: CGFloat) async -> UIImage? {
        onImageLoad?()
        return nil
    }
    func fontResolver() -> BrowserFontResolver? { nil }
    func prepareFonts(requests: Set<BrowserFontRequest>) async {
        preparedFontRequests.append(requests)
    }

    enum MockError: Error { case failed }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

/// Engine contract: page mapping, position restore, anchors, links, atomic
/// fallback, theme change — through the full PageRenderingProvider surface.
@MainActor
struct BrowserLayoutPageEngineTests {

    /// `translated` turns on 整章翻譯.
    private func makeSettings(fontSize: CGFloat = 17, translated: Bool = false) -> ReaderRenderSettings {
        var settings = ReaderRenderSettings(
            theme: "paper",
            textColor: .black,
            backgroundColor: .white,
            fontSize: fontSize,
            lineHeightMultiple: 1.4,
            lineSpacing: 0,
            paragraphSpacing: 6,
            letterSpacing: 0,
            marginH: 12,
            marginV: 12,
            footerHeight: 24,
            contentInsets: UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        )
        if translated { settings.translation = ReaderTranslationPresentation(mode: .bilingual) }
        return settings
    }

    private func makeEngine(
        chapters: [MockBrowserLayoutResource.Chapter],
        fontSize: CGFloat = 17,
        fontPostScriptName: String? = nil,
        mode: EPUBLayoutEngineMode = .browserAuto,
        translated: Bool = false,
        translations: [String: String] = [:]
    ) async -> (engine: BrowserLayoutPageEngine, resource: MockBrowserLayoutResource) {
        let resource = MockBrowserLayoutResource(chapters: chapters)
        var settings = makeSettings(fontSize: fontSize, translated: translated)
        settings.fontPostScriptName = fontPostScriptName
        let engine = BrowserLayoutPageEngine(resource: resource, settings: settings, mode: mode)
        if !translations.isEmpty { engine.translationSource = FixedTranslations(translations) }
        await engine.start(renderSize: CGSize(width: 300, height: 400), bookId: "test")
        return (engine, resource)
    }

    private func plainChapter(_ text: String, index: Int = 0) -> MockBrowserLayoutResource.Chapter {
        MockBrowserLayoutResource.Chapter(
            title: "Chapter \(index)",
            href: "chapter\(index).xhtml",
            html: "<html><body><p>\(text)</p></body></html>",
            css: []
        )
    }

    @Test func selectedEPUBFontOverridesAuthorFamilyAndResets() async throws {
        let chapter = MockBrowserLayoutResource.Chapter(title: "Fonts", href: "fonts.xhtml",
            html: "<html><body><p style=\"font-family:Georgia\">Regular <b>Bold</b> <i>Italic</i></p></body></html>", css: [])
        let (engine, _) = await makeEngine(chapters: [chapter], fontPostScriptName: "Courier")
        func textItems() throws -> [DisplayTextItem] {
            let vc = try #require(engine.pageViewController(at: 0) as? BrowserLayoutPageViewController)
            return vc.pageView.displayList.items.compactMap { if case .text(let t) = $0 { return t }; return nil }
        }
        let items = try textItems()
        #expect(!items.isEmpty)
        #expect(items.allSatisfy { $0.font.familyName == "Courier" })
        #expect(try #require(items.first { $0.text.contains("Bold") }).font.fontDescriptor.symbolicTraits.contains(.traitBold))
        #expect(try #require(items.first { $0.text.contains("Italic") }).font.fontDescriptor.symbolicTraits.contains(.traitItalic))
        let source = engine.chapterText(forSpine: 0)
        engine.updateRenderSettings(makeSettings())
        await engine.invalidateLayout(newSize: CGSize(width: 300, height: 400))
        #expect(try textItems().allSatisfy { $0.font.familyName == "Georgia" })
        #expect(engine.chapterText(forSpine: 0) == source)
    }

    @Test func browserChapterPagesAndOffsetMapping() async throws {
        let chapter = plainChapter(String(repeating: "The quick brown fox jumps over the lazy dog. ", count: 20))
        let (engine, _) = await makeEngine(chapters: [chapter])
        #expect(engine.choice(for: 0)?.isBrowser == true)
        #expect(engine.totalPages >= 2)

        // charOffset → page → charOffset round trip lands within the same page.
        let offset = 200
        let page = engine.pageIndex(forSpine: 0, charOffset: offset)
        let (spine, restoredOffset) = engine.charOffset(forPage: page)
        #expect(spine == 0)
        let restoredPage = engine.pageIndex(forSpine: 0, charOffset: restoredOffset)
        #expect(restoredPage == page)

        // Page view vends and carries its reading position.
        let vc = engine.pageViewController(at: page)
        #expect(vc is BrowserLayoutPageViewController)
        let position = (vc as? CoreTextReadingPositionProviding)?.coreTextReadingPosition
        #expect(position?.spineIndex == 0)

        // `pageSourceRanges` is now STORED and refreshed by `pages`'s didSet
        // (it used to re-walk every fragment on every access, inside a binary
        // search). It must stay in step with the pages the chapter ended with.
        let layout = try #require(engine.testChapterLayout?.layout)
        #expect(layout.pageSourceRanges.count == layout.pages.count,
                "stale page ranges: \(layout.pageSourceRanges.count) ranges for \(layout.pages.count) pages")
        let pagination = try #require(engine.chapterPagination(forSpine: 0, charOffset: restoredOffset))
        #expect(pagination.localPageIndex == page)
        #expect(pagination.displayPageCount == layout.pages.count)
        #expect(engine.chapterText(forSpine: 0)?.contains("quick brown fox") == true)
    }

    /// The middle chapter holds a float in a float, which admission reports: the browser
    /// engine lays it out all the same (it went to the legacy engine until the reader laid
    /// out every chapter admission reports), and its pages join the walk like any other.
    @Test func everyPageStartRoundTripsAndTapWalkerAdvances() async throws {
        let (engine, _) = await makeEngine(chapters: [
            plainChapter(String(repeating: "每一頁的起點必須屬於該頁，點擊翻頁不能返回原頁。", count: 120)),
            .init(title: "Reported chapter", href: "chapter1.xhtml",
                  html: "<html><body><div style=\"float: left\"><div style=\"float: left\">x</div></div><p>Reported content</p></body></html>", css: []),
            plainChapter(String(repeating: "Browser prose after the reported chapter. ", count: 60), index: 2)
        ])
        _ = await engine.preloadChapter(at: 1)
        _ = await engine.preloadChapter(at: 2)
        #expect(engine.choice(for: 1)?.isBrowser == true)
        #expect(engine.chapterText(forSpine: 1)?.contains("Reported content") == true)
        #expect(engine.choice(for: 2)?.isBrowser == true)
        #expect(engine.totalPages > 3)
        for page in 0..<engine.totalPages {
            let position = try #require(engine.readingPosition(forPage: page))
            #expect(engine.pageIndex(for: position) == page, "page start round trip: \(page)")
            let pageVC = try #require(engine.pageViewController(at: page) as? any PageIndexProviding)
            #expect(pageVC.globalPageIndex == page, "A fallback controller must use its owning engine's page space")
            let positionedVC = try #require(engine.pageViewController(for: position) as? any PageIndexProviding)
            #expect(positionedVC.globalPageIndex == page)
            if page + 1 < engine.totalPages {
                let next = try #require(engine.positionAfter(position))
                #expect(engine.pageIndex(for: next) == page + 1)
                #expect(engine.positionBefore(next) == position)
            }
        }
    }

    /// A chapter with nothing in it to draw — a cover whose `<svg>` was left empty —
    /// is one blank page of the browser engine. It used to go to the legacy engine,
    /// which drew the same nothing: ten such chapters in one test book.
    @Test func aChapterWithNothingToDrawIsOneBlankBrowserPage() async throws {
        let blank = MockBrowserLayoutResource.Chapter(
            title: "cover", href: "c0.xhtml",
            html: "<html><body><div><svg xmlns=\"http://www.w3.org/2000/svg\" width=\"100%\" height=\"100%\" viewBox=\"0 0 563 751\"></svg></div></body></html>",
            css: [])
        let next = MockBrowserLayoutResource.Chapter(
            title: "ch1", href: "c1.xhtml", html: "<html><body><p>Real chapter text.</p></body></html>", css: [])
        let resource = MockBrowserLayoutResource(chapters: [blank, next])
        let settings = makeSettings()
        let engine = BrowserLayoutPageEngine(resource: resource, settings: settings, mode: .browserAuto)
        await engine.start(renderSize: CGSize(width: 390, height: 844), bookId: "blank")
        _ = await engine.preloadChapter(at: 1)

        #expect(engine.choice(for: 0)?.isBrowser == true, "an empty chapter stays on the browser engine")
        #expect(engine.testLayout(for: 0)?.pages.count == 1)
        #expect(engine.choice(for: 1)?.isBrowser == true)
        // One page for the blank chapter, then the next chapter's.
        #expect(engine.totalPages >= 2)
    }

    @Test func longPressSelectsSemanticParagraphWithoutChangingSourceOffsets() async throws {
        let chapter = MockBrowserLayoutResource.Chapter(
            title: "paragraphs", href: "p.xhtml",
            html: "<html><body><p>第一段<em>包含行內文字</em>。</p><p>第二段不應一起反白。</p></body></html>", css: []
        )
        let (engine, _) = await makeEngine(chapters: [chapter])
        let controller = try #require(engine.pageViewController(at: 0) as? BrowserLayoutPageViewController)
        let source = try #require(engine.chapterText(forSpine: 0))
        #expect(source == "第一段包含行內文字。第二段不應一起反白。")
        let range = (source as NSString).range(of: "第一段")
        let rect = try #require(BrowserTextGeometry.rects(in: controller.pageView.displayList, range: range).first)
        let interaction = try #require(controller.pageView.textInteraction)
        interaction.begin(at: CGPoint(x: rect.midX, y: rect.midY))
        #expect(interaction.selection.selectedTextForCopy == "第一段包含行內文字。")
        let second = (source as NSString).range(of: "第二段")
        let secondRect = try #require(BrowserTextGeometry.rects(in: controller.pageView.displayList, range: second).first)
        interaction.clear()
        interaction.begin(at: CGPoint(x: secondRect.midX, y: secondRect.midY))
        #expect(interaction.selection.selectedRange?.location == second.location)
        #expect(interaction.selection.selectedTextForCopy == "第二段不應一起反白。")
    }

    @Test func browserPageReceivesBackgroundAndSupportsVoiceOverAndPlayback() async throws {
        let (engine, _) = await makeEngine(chapters: [plainChapter("The quick brown fox jumps.")])
        let backgroundURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("browser-background-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: backgroundURL) }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        try #require(image.pngData()).write(to: backgroundURL)
        var settings = makeSettings()
        settings.readerBackgroundImageURL = backgroundURL
        engine.updateRenderSettings(settings)
        let controller = try #require(engine.pageViewController(at: 0) as? BrowserLayoutPageViewController)
        controller.loadViewIfNeeded()
        let view = controller.pageView
        #expect(view.readerBackgroundImage != nil)
        var actions: [TouchAction] = []
        view.onAccessibilityAction = { actions.append($0) }
        #expect(view.accessibilityLabel?.contains("quick brown fox") == true)
        #expect(view.accessibilityCustomActions?.count == 5)
        #expect(view.accessibilityCustomActions?.contains { $0.name == localized("選取文字") } == true)
        #expect(view.accessibilityActivate())
        #expect(view.accessibilityScroll(.left))
        #expect(actions == [.toggleMenu, .nextPage])

        view.setPlaybackHighlight(ReaderPlaybackHighlight(text: "quick brown fox"))
        #expect(view.playbackWash?.rects.isEmpty == false)
        view.setPlaybackHighlight(nil)
        #expect(view.playbackWash == nil)
    }

    /// VoiceOver reads an ordered list's numbers where its items start and each
    /// paragraph on a line of its own (YueduCoreText `DisplayList.spokenText`);
    /// a bullet says nothing. The counters own no source characters, so the
    /// page's source text, which listening reads, has none of them.
    @Test func browserPageReadsListNumbersAndParagraphsToVoiceOver() async throws {
        let chapter = MockBrowserLayoutResource.Chapter(title: "Lists", href: "lists.xhtml",
            html: "<html><body><ol><li>Apple</li><li>Banana</li></ol><ul><li>Pear</li></ul><p>End.</p></body></html>",
            css: [])
        let (engine, _) = await makeEngine(chapters: [chapter])
        let controller = try #require(engine.pageViewController(at: 0) as? BrowserLayoutPageViewController)
        controller.loadViewIfNeeded()
        let view = controller.pageView
        #expect(view.accessibilityLabel == "1. Apple\n2. Banana\nPear\nEnd.")
        #expect(view.pageSourceText == "AppleBananaPearEnd.")

        // The page starts with a counter; "選取文字" starts at the first text with
        // source characters instead.
        let select = try #require(view.accessibilityCustomActions?.first { $0.name == localized("選取文字") })
        #expect(select.actionHandler?(select) == true)
        #expect(view.textInteraction?.selection.hasSelection == true)
    }

    /// A page whose chapter layout has not reached it yet must still identify
    /// ITSELF. The placeholder used to be default-constructed
    /// (`PlaceholderPageViewController()`), reporting `globalPageIndex == 0`
    /// and a nil reading position; when the turn settled,
    /// `CoreTextPagedView.Coordinator.readingPosition(from:)` fell back to that
    /// 0 and resolved it to spine 0 / offset 0 — so turning a page while a
    /// chapter was still paginating threw the reader back to the front cover.
    @Test func placeholderForUnlaidChapterCarriesItsOwnPageIndex() async throws {
        let text = String(repeating: "The quick brown fox jumps over the lazy dog. ", count: 20)
        let (engine, _) = await makeEngine(chapters: [
            plainChapter(text, index: 0),
            plainChapter(text, index: 1),
        ])
        // start() preloads chapter 0 only — chapter 1 has no pages yet.
        let target = engine.pageIndex(forSpine: 1, charOffset: 0)
        #expect(target > 0, "chapter 1 must not begin at global page 0")

        let vc = engine.pageViewController(at: target)
        let placeholder = try #require(
            vc as? PlaceholderPageViewController,
            "an un-laid-out chapter page should vend a placeholder"
        )
        #expect(placeholder.globalPageIndex == target,
                "placeholder reported page \(placeholder.globalPageIndex), expected \(target)")
        #expect(placeholder.coreTextReadingPosition?.spineIndex == 1,
                "placeholder must anchor to its OWN chapter, not the book start")
    }

    @Test func positionRestoresNearOffsetAfterInvalidate() async throws {
        let text = String(repeating: "The quick brown fox jumps over the lazy dog. ", count: 30)
        let (engine, _) = await makeEngine(chapters: [plainChapter(text)])
        let offset = 600
        let pageBefore = engine.pageIndex(forSpine: 0, charOffset: offset)
        _ = engine.pageViewController(at: pageBefore)  // sets currentPage

        await engine.invalidateLayout(newSize: CGSize(width: 260, height: 360))

        // After re-layout with a different size, the offset restores to the
        // SAME vicinity (not the old page number).
        let pageAfter = engine.pageIndex(forSpine: 0, charOffset: offset)
        let (_, offsetAfter) = engine.charOffset(forPage: pageAfter)
        #expect(abs(offsetAfter - offset) < 600)  // within a couple of pages
    }

    @Test func fontChangeRestoresByOffsetNotPageNumber() async throws {
        let text = String(repeating: "The quick brown fox jumps over the lazy dog. ", count: 30)
        let (engine, _) = await makeEngine(chapters: [plainChapter(text)], fontSize: 17)
        let offset = 600
        let pageSmall = engine.pageIndex(forSpine: 0, charOffset: offset)
        #expect(pageSmall != 0)

        // Larger font → fewer chars per page → same offset must map to a
        // LATER page, and the restored offset stays near 600.
        engine.updateRenderSettings(makeSettings(fontSize: 24))
        await engine.invalidateLayout(newSize: CGSize(width: 300, height: 400))
        let pageLarge = engine.pageIndex(forSpine: 0, charOffset: offset)
        #expect(pageLarge >= pageSmall)
        let (_, restored) = engine.charOffset(forPage: pageLarge)
        #expect(abs(restored - offset) < 600)
    }

    @Test func anchorNavigation() async throws {
        let html = """
        <html><body><p id="mark">Target paragraph with anchor.</p><p>More text.</p></body></html>
        """
        let chapter = MockBrowserLayoutResource.Chapter(title: "c", href: "c.xhtml", html: html, css: [])
        let (engine, _) = await makeEngine(chapters: [chapter])
        let offset = try #require(engine.charOffset(forSpine: 0, fragment: "mark"))
        let page = engine.pageIndex(forSpine: 0, charOffset: offset)
        let (_, restored) = engine.charOffset(forPage: page)
        #expect(abs(restored - offset) < 100)
    }

    @Test func linkResolutionNavigatesToTargetChapter() async throws {
        let c0 = plainChapter("First chapter text.", index: 0)
        let c1 = plainChapter("Second chapter text.", index: 1)
        let (engine, _) = await makeEngine(chapters: [c0, c1])
        // Link from chapter 0 to chapter1.xhtml.
        let page = await engine.resolveInternalLink("chapter1.xhtml", fromSpineIndex: 0)
        let (spine, _) = engine.localPosition(for: try #require(page))
        #expect(spine == 1)
    }

    /// A float inside a float is what admission reports: the browser engine lays the
    /// chapter out all the same, every character kept. It handed the whole chapter to the
    /// legacy engine until then.
    @Test func aChapterAdmissionReportsIsTheBrowserEngines() async throws {
        let chapter = MockBrowserLayoutResource.Chapter(
            title: "floaty",
            href: "f.xhtml",
            html: "<html><body><div style=\"float: left\"><div style=\"float: left\">x</div></div><p>after</p></body></html>",
            css: []
        )
        let (engine, _) = await makeEngine(chapters: [chapter])
        #expect(engine.choice(for: 0)?.isBrowser == true)
        #expect(engine.testChapterLayoutStates[0] == .ready)
        #expect(engine.chapterText(forSpine: 0)?.contains("x") == true)
        #expect(engine.chapterText(forSpine: 0)?.contains("after") == true)
        #expect(engine.pageViewController(at: 0) is BrowserLayoutPageViewController)
    }

    /// A highlight added or removed reaches a page already on screen, drawn there in place: the
    /// reader no longer reloads the page for it.
    @Test func annotationsRedrawAPageAlreadyVended() async throws {
        let (engine, _) = await makeEngine(chapters: [plainChapter("First words of the chapter.")])
        let vc = try #require(engine.pageViewController(at: 0) as? BrowserLayoutPageViewController)
        vc.loadViewIfNeeded()
        let highlight = CoreTextTextAnnotation(spineIndex: 0, range: NSRange(location: 0, length: 5),
                                               style: .highlight, color: .yellow)
        var reloads = 0
        engine.onChapterReady = { _ in reloads += 1 }
        engine.setTextAnnotations([highlight])
        #expect(vc.pageView.textInteraction?.annotations == [highlight])
        #expect(vc.pageView.subviews.contains { ($0 as? InteractionOverlayView)?.showsHandles == false })
        engine.setTextAnnotations([])
        #expect(!vc.pageView.subviews.contains { ($0 as? InteractionOverlayView)?.showsHandles == false })
        #expect(reloads == 0)
    }

    /// 整章翻譯 lays the chapter out on the browser engine: each translation after its
    /// paragraph, and the service is sent the chapter's paragraphs, one a line.
    @Test func translationLaysOutOnTheBrowserEngine() async throws {
        let chapter = MockBrowserLayoutResource.Chapter(
            title: "translated", href: "t.xhtml",
            html: "<html><body><p>First paragraph.</p><p>Second paragraph.</p></body></html>", css: [])
        let (engine, _) = await makeEngine(chapters: [chapter], translated: true,
                                                     translations: ["First paragraph.": "第一段的譯文。"])
        #expect(engine.choice(for: 0)?.isBrowser == true)
        let vc = try #require(engine.pageViewController(at: 0) as? BrowserLayoutPageViewController)
        let drawn = vc.pageView.displayList.items.compactMap { item -> String? in
            if case .text(let text) = item { return text.renderedTextOverride ?? text.text }
            return nil
        }.joined()
        #expect(drawn.contains("第一段的譯文"), "\(drawn)")
        #expect(drawn.contains("Second paragraph"))
        let source = try #require(engine.chapterText(forSpine: 0) as NSString?)
        let first = try #require(engine.chapterTranslationText(forSpine: 0, readingOffset: 0))
        #expect(first.text == "First paragraph.\nSecond paragraph.")
        #expect(first.readingOffset == 0)
        let second = try #require(engine.chapterTranslationText(
            forSpine: 0, readingOffset: source.range(of: "paragraph.", options: .backwards).location))
        #expect(second.readingOffset == ("First paragraph.\n" as NSString).length)
    }

    /// A chapter publishes its first page before the rest are laid out, and counts only that
    /// page until they are, so the page numbering puts the next chapter right after it. A turn
    /// from it goes on in the chapter, to the first character not laid out yet.
    @Test func turnFromAChapterLaidOutInPartGoesOnInIt() async throws {
        let long = MockBrowserLayoutResource.Chapter(
            title: "Long", href: "long.xhtml",
            html: "<html><body>" + String(repeating: "<p>Reading page, line after line.</p>", count: 120)
                + "</body></html>", css: [])
        let (engine, _) = await makeEngine(chapters: [plainChapter("First chapter text.", index: 0), long,
                                                      plainChapter("Third chapter text.", index: 2)])
        var stepsInPart: [CoreTextReadingPosition?] = []
        engine.onChapterReady = { spine in
            guard spine == 1, !engine.chapterIsLaidOut(1), stepsInPart.isEmpty else { return }
            stepsInPart.append(engine.positionAfter(.chapterStart(1)))
        }
        _ = await engine.preloadChapter(at: 1)
        let step = try #require(stepsInPart.first ?? nil, "no turn was offered from the first page published")
        #expect(step.spineIndex == 1)
        #expect(step.charOffset > 0)
        // Laid out in full, that place is the chapter's second page.
        #expect(engine.pageIndex(for: step) == engine.pageIndex(for: .chapterStart(1)).map { $0 + 1 })
    }

    /// A chapter whose text all fits on its first page has nothing left to lay out: a turn from
    /// it in that window goes on to the next chapter, not to a place on the page on screen.
    @Test func turnFromAOnePageChapterLaidOutInPartGoesOnToTheNext() async throws {
        let (engine, _) = await makeEngine(chapters: (0..<3).map { plainChapter("Chapter text \($0).", index: $0) })
        var stepsInPart: [CoreTextReadingPosition?] = []
        engine.onChapterReady = { spine in
            guard spine == 1, !engine.chapterIsLaidOut(1), stepsInPart.isEmpty else { return }
            stepsInPart.append(engine.positionAfter(.chapterStart(1)))
        }
        _ = await engine.preloadChapter(at: 1)
        try #require(!stepsInPart.isEmpty, "the first page was not published before the rest")
        #expect(stepsInPart.first == .some(.chapterStart(2)))
    }

    /// The app leaving the foreground cancels a chapter part-way. Counted as whole, it ended at
    /// the pages published so far, and the next turn skipped the rest of it.
    @Test func turnFromAChapterCutShortGoesOnInIt() async throws {
        let long = MockBrowserLayoutResource.Chapter(
            title: "Long", href: "long.xhtml",
            html: "<html><body>" + String(repeating: "<p>Reading page, line after line.</p>", count: 120)
                + "</body></html>", css: [])
        let (engine, _) = await makeEngine(chapters: [plainChapter("First chapter text.", index: 0), long,
                                                      plainChapter("Third chapter text.", index: 2)])
        var cut = false
        engine.onChapterReady = { spine in
            guard spine == 1, !cut, !engine.chapterIsLaidOut(1) else { return }
            cut = true
            engine.cancelPendingWork(cause: .appPhaseChange)
        }
        _ = await engine.preloadChapter(at: 1)
        try #require(cut, "the first page was not published before the rest")
        #expect(!engine.chapterIsLaidOut(1))
        let step = try #require(engine.positionAfter(.chapterStart(1)))
        #expect(step.spineIndex == 1)
        #expect(step.charOffset > 0)
        #expect(engine.pageIndex(for: step) == nil, "that page is still to be laid out")

        _ = await engine.preloadChapter(at: 1)
        #expect(engine.chapterIsLaidOut(1))
        #expect(engine.pageIndex(for: step) == engine.pageIndex(for: .chapterStart(1)).map { $0 + 1 })
    }

    /// 整章翻譯: the text of a short chapter all fits on its first page and its translation runs
    /// on. The turn waits for those pages instead of leaving the chapter.
    @Test func turnFromATranslationStillLayingOutStaysInTheChapter() async throws {
        let translation = String(repeating: "很長的一段譯文，一行接著一行。", count: 120)
        let (engine, _) = await makeEngine(chapters: (0..<3).map { plainChapter("Chapter text \($0).", index: $0) },
                                           translated: true, translations: ["Chapter text 1.": translation])
        var stepsInPart: [CoreTextReadingPosition?] = []
        engine.onChapterReady = { spine in
            guard spine == 1, !engine.chapterIsLaidOut(1), stepsInPart.isEmpty else { return }
            stepsInPart.append(engine.positionAfter(.chapterStart(1)))
        }
        _ = await engine.preloadChapter(at: 1)
        try #require(!stepsInPart.isEmpty, "the first page was not published before the rest")
        #expect(stepsInPart.first == .some(nil))
        #expect(engine.positionAfter(.chapterStart(1))?.spineIndex == 1, "the translation goes on to a second page")
    }

    /// Back from a chapter's first page into one not laid out yet, the turn lands on that
    /// chapter's end. It counts as one page until it is laid out, which named its start.
    @Test func turnBackIntoAChapterNotLaidOutLandsOnItsEnd() async throws {
        let (engine, _) = await makeEngine(chapters: (0..<3).map { plainChapter("Chapter text \($0).", index: $0) })
        _ = await engine.preloadChapter(at: 2)
        try #require(!engine.chapterIsLaidOut(1))
        #expect(engine.positionBefore(.chapterStart(2)) == .chapterEnd(1))

        _ = await engine.preloadChapter(at: 1)
        let lastPage = try #require(engine.lastPageIndex(ofChapter: 1))
        #expect(engine.positionBefore(.chapterStart(2)) == engine.readingPosition(forPage: lastPage))
    }

    /// The Mac draws pages itself from `pageContent(at:)`: a laid-out page with its start, a
    /// chapter not laid out yet as loading (its layout started), a failed chapter as its message.
    @Test func pageContentNamesPagesLoadingChaptersAndFailures() async throws {
        let chapters = [plainChapter("First chapter text.", index: 0), plainChapter("Second chapter text.", index: 1),
                        plainChapter("Third chapter text.", index: 2)]
        let (engine, resource) = await makeEngine(chapters: chapters)
        #expect(engine.chapterIsLaidOut(0))
        #expect(!engine.chapterIsLaidOut(1))
        guard case .page(_, let start) = engine.pageContent(at: 0) else {
            Issue.record("expected the first chapter's page, got \(engine.pageContent(at: 0))")
            return
        }
        #expect(start == CoreTextReadingPosition(spineIndex: 0, charOffset: 0))

        let second = try #require(engine.lastPageIndex(ofChapter: 1))
        guard case .loading(let title, let position) = engine.pageContent(at: second) else {
            Issue.record("expected loading, got \(engine.pageContent(at: second))")
            return
        }
        #expect(title == "Chapter 1")
        #expect(position == .chapterStart(1))

        resource.failChapterHTML.insert(2)
        await engine.notifyChapterDataChanged(at: 2)
        #expect(engine.chapterIsLaidOut(2))
        let third = try #require(engine.lastPageIndex(ofChapter: 2))
        guard case .message(let failedTitle, let text, _) = engine.pageContent(at: third) else {
            Issue.record("expected the failure message, got \(engine.pageContent(at: third))")
            return
        }
        #expect(failedTitle == "Chapter 2")
        #expect(!text.isEmpty)
    }

    /// A page drawn once is cached by its chapter and its page in the chapter, not by its page in
    /// the book: a chapter before it laid out later moves it, and the number it had now belongs to
    /// another page (a backward turn after a jump drew the old page again).
    @Test func pageCacheFollowsAPageMovedByAnEarlierChapter() async throws {
        let long = String(repeating: "A long chapter that fills several pages of the reader. ", count: 120)
        let chapters = [plainChapter("Opening.", index: 0), plainChapter(long, index: 1),
                        plainChapter("Third chapter text.", index: 2)]
        let (engine, _) = await makeEngine(chapters: chapters)
        await engine.preloadChapter(at: 2)
        let thirdStart = try #require(engine.pageIndex(for: .chapterStart(2)))
        guard case .page(let before, _) = engine.pageContent(at: thirdStart) else {
            Issue.record("expected the third chapter's first page, got \(engine.pageContent(at: thirdStart))")
            return
        }
        await engine.preloadChapter(at: 1)
        let moved = try #require(engine.pageIndex(for: .chapterStart(2)))
        #expect(moved > thirdStart)

        guard case .page(let nowThere, let position) = engine.pageContent(at: thirdStart) else {
            Issue.record("expected a page of the second chapter, got \(engine.pageContent(at: thirdStart))")
            return
        }
        #expect(position.spineIndex == 1)
        #expect(!nowThere.hasSameContents(as: before))
        guard case .page(let again, _) = engine.pageContent(at: moved) else {
            Issue.record("expected the third chapter's first page, got \(engine.pageContent(at: moved))")
            return
        }
        #expect(again.hasSameContents(as: before))
    }

    /// A chapter the browser engine cannot show is its own failure page: one page,
    /// never handed to the legacy engine, which would only have hidden why.
    @Test func unreadableChapterShowsFailurePage() async throws {
        let chapter = plainChapter("Text that will fail to load.", index: 0)
        let (engine, resource) = await makeEngine(chapters: [chapter])
        resource.failChapterHTML.insert(0)
        await engine.notifyChapterDataChanged(at: 0)
        #expect(engine.choice(for: 0)?.isBrowser == true)
        guard case .failedDiagnostic(let page) = engine.testChapterLayoutStates[0] else {
            Issue.record("expected failedDiagnostic, got \(String(describing: engine.testChapterLayoutStates[0]))")
            return
        }
        #expect(page.reason == .resourceFailure("chapterHTML"))
        #expect(engine.totalPages == 1)
        #expect(engine.pageViewController(at: 0) is BrowserChapterFailureViewController)
        #expect(engine.pageViewController(for: .chapterStart(0)) is BrowserChapterFailureViewController)
        #expect(await engine.preloadChapter(at: 0) == .buildFailed)
    }

    /// A chapter that failed is settled: a refresh's cancel must not send it through
    /// the engine again (it is retried only when its data or the layout changes).
    @Test func failedChapterIsSettledAcrossCancels() async throws {
        let chapters = [
            plainChapter("First chapter.", index: 0),
            plainChapter(String(repeating: "Second chapter text. ", count: 40), index: 1),
        ]
        let (engine, resource) = await makeEngine(chapters: chapters)
        resource.failChapterHTML.insert(1)
        await engine.notifyChapterDataChanged(at: 1)
        await engine.preloadChapter(at: 1)
        guard case .failedDiagnostic = engine.testChapterLayoutStates[1] else {
            Issue.record("expected failedDiagnostic, got \(String(describing: engine.testChapterLayoutStates[1]))")
            return
        }
        let reads = resource.chapterHTMLReads[1, default: 0]
        for _ in 0..<3 {
            engine.cancelPendingWork(cause: .refreshTransaction)
            #expect(await engine.preloadChapter(at: 1) == .buildFailed)
        }
        #expect(resource.chapterHTMLReads[1, default: 0] == reads, "a settled failure was read again after a cancel")
        #expect(engine.choice(for: 1)?.isBrowser == true)
        // Its data changing is a reason to try again.
        resource.failChapterHTML.remove(1)
        await engine.notifyChapterDataChanged(at: 1)
        #expect(await engine.preloadChapter(at: 1).isReady)
        #expect(engine.testChapterLayoutStates[1] == .ready)
    }

    @Test func themeChangeKeepsBrowserPages() async throws {
        let chapter = plainChapter("Theme text.")
        let (engine, _) = await makeEngine(chapters: [chapter])
        engine.applyThemeChange(textColor: .systemBlue, backgroundColor: .systemGray6)
        let vc = engine.pageViewController(at: 0)
        guard let pageVC = vc as? BrowserLayoutPageViewController else {
            Issue.record("expected browser page")
            return
        }
        let textItems = pageVC.pageView.displayList.items.compactMap { item -> DisplayTextItem? in
            if case .text(let t) = item { return t }
            return nil
        }
        let first = try #require(textItems.first)
        #expect(first.color == UIColor.systemBlue)
    }

    /// The page's background picture loads after the chapter's colours are set and before its
    /// first page is published: a theme picked then used to leave the old theme's text.
    @Test func themeChangeDuringLayoutRecoloursTheChapter() async throws {
        let chapter = MockBrowserLayoutResource.Chapter(
            title: "Theme", href: "theme.xhtml", html: "<html><body><p>Theme text.</p></body></html>",
            css: ["body { background-image: url(paper.png); }"]
        )
        let (engine, resource) = await makeEngine(chapters: [chapter])
        var changes = 0
        resource.onImageLoad = {
            changes += 1
            engine.applyThemeChange(textColor: .systemBlue, backgroundColor: .systemGray6)
        }
        await engine.invalidateLayout(newSize: CGSize(width: 320, height: 420), ensuringSpine: 0)
        try #require(changes > 0)
        let pageVC = try #require(engine.pageViewController(at: 0) as? BrowserLayoutPageViewController)
        let colors = pageVC.pageView.displayList.items.compactMap { item -> UIColor? in
            if case .text(let text) = item { return text.color }
            return nil
        }
        #expect(!colors.isEmpty)
        #expect(colors.allSatisfy { $0 == UIColor.systemBlue })
    }

    @Test func readingPositionRoundTrip() async throws {
        let chapter = plainChapter(String(repeating: "A sentence for position mapping. ", count: 10))
        let (engine, _) = await makeEngine(chapters: [chapter])
        let page = engine.totalPages - 1
        let position = try #require(engine.readingPosition(forPage: page))
        let restored = engine.pageIndex(for: position)
        #expect(restored == page)
    }

    /// 回饋中心 #256: a book reopened on the first page of the chapter it was closed in. The
    /// opening restore is delivered by the executor settling on the restore's page, and asks
    /// the engine for that page with `pageIndex(for:)`, which must name a page only once the
    /// chapter's layout covers the offset. The browser engine answered for a chapter with no
    /// layout yet (its 載入中 page, the chapter's base) and for one with only its first page
    /// published (every offset clamped to that page), so the executor showing the chapter's
    /// start "delivered" the restore and the reader stayed there.
    @Test func openingRestoreIsNotDeliveredByAChapterStillLayingOut() async throws {
        let text = String(repeating: "The quick brown fox jumps over the lazy dog. ", count: 200)
        let (engine, _) = await makeEngine(chapters: [plainChapter("Cover", index: 0), plainChapter(text, index: 1)])
        let chapterStart = engine.pageIndex(forSpine: 1, charOffset: 0)
        let saved = CoreTextReadingPosition(spineIndex: 1, charOffset: 6000)

        // No layout: the chapter is one 載入中 page, which is not the restore's page.
        #expect(engine.pageIndex(for: saved) == nil, "a chapter with no layout named a page for a saved offset")
        #expect(engine.estimatedGlobalPage(for: saved) == chapterStart)
        let restore = ReaderOpeningRestore()
        restore.target = (chapterIndex: 1, charOffset: saved.charOffset, translationOffset: nil)
        #expect(!restore.pageSettled(chapterStart, pageIndex: { engine.pageIndex(for: $0) }),
                "the 載入中 page delivered the restore")

        // First page published, the rest still laying out: the executor shows the chapter's
        // first page, which is not the restore's page either.
        var settledOnFirstPublish: Bool?
        engine.onChapterReady = { spine in
            guard spine == 1, settledOnFirstPublish == nil else { return }
            settledOnFirstPublish = restore.pageSettled(chapterStart, pageIndex: { engine.pageIndex(for: $0) })
        }
        let resolution = await restore.resolve(
            chapterCount: 2,
            preload: { _ = await engine.preloadChapter(at: $0) },
            pageIndex: { engine.pageIndex(for: $0) }
        )
        #expect(settledOnFirstPublish == false, "the chapter's first page delivered the restore before the chapter was laid out")
        guard case let .restore(position, page) = resolution else {
            Issue.record("the restore was not applied once the chapter was laid out: \(resolution)")
            return
        }
        #expect(position == saved)
        #expect(page > chapterStart, "the restore landed on the chapter's first page")
        #expect(engine.charOffset(forPage: page).charOffset <= saved.charOffset)
    }

    /// Crashlytics db641b67: every refresh transaction calls `cancelPendingWork` and the
    /// paged refresh then preloads the visible spine. Cancelling dropped the finished
    /// chapter's `.ready`, so each refresh laid the whole chapter out again — 3–5 s of
    /// main thread per round on a large EPUB chapter, for two minutes.
    @Test func cancellingPendingWorkKeepsAFinishedChapter() async throws {
        let chapter = plainChapter(String(repeating: "Una frase para llenar el capítulo. ", count: 80))
        let (engine, _) = await makeEngine(chapters: [chapter])
        #expect(engine.testSessionEnsureTotals[0] == 1)
        let pages = engine.totalPages
        for _ in 0..<5 {
            engine.cancelPendingWork(cause: .refreshTransaction)
            let outcome = await engine.preloadChapter(at: 0)
            #expect(outcome.isReady)
        }
        #expect(engine.testSessionEnsureTotals[0] == 1, "a finished chapter was laid out again after a cancel")
        #expect(engine.totalPages == pages)
        #expect(engine.testChapterLayoutStates[0] == .ready)
    }

    /// THE LIVELOCK REGRESSION: an image-only / zero-page chapter under
    /// browserForced MUST publish a terminal diagnostic page (1 page, browser
    /// engine, never re-ensured). Position queries must not start a second
    /// session, and the reader must be able to turn past the diagnostic.
    @Test func browserForcedImageOnlyChapterPublishesDiagnosticPage() async throws {
        // A chapter that lays out ZERO pages: a cover whose only picture did not load (a
        // vector svg until the reader drew those for 0.39.0). Forced mode publishes the
        // browser engine's diagnostic page.
        let emptyCover = MockBrowserLayoutResource.Chapter(
            title: "cover",
            href: "c0.xhtml",
            html: "<html><body><img src=\"missing-cover.png\" alt=\"\"/></body></html>",
            css: []
        )
        let nextChapter = MockBrowserLayoutResource.Chapter(
            title: "ch1", href: "c1.xhtml",
            html: "<html><body><p>Real chapter text to keep the reader moving.</p></body></html>",
            css: []
        )
        let resource = MockBrowserLayoutResource(chapters: [emptyCover, nextChapter])
        let settings = makeSettings()
        // Forced mode is injected, never set on the global: two tests in this
        // suite run in parallel, and flipping a shared `var` made the capability
        // fallback test fail depending on interleaving.
        let engine = BrowserLayoutPageEngine(
            resource: resource, settings: settings,
            mode: .browserForced, showDebugOverlay: true
        )
        await engine.start(renderSize: CGSize(width: 390, height: 844), bookId: "rg")

        // Choice stays BROWSER — the browser engine owns the diagnostic page.
        #expect(engine.choice(for: 0)?.isBrowser == true)
        // State is a TERMINAL unsupported diagnostic (image-only document).
        let state = engine.testChapterLayoutStates[0]
        guard case .unsupportedDiagnostic(let page) = state else {
            Issue.record("expected unsupportedDiagnostic state, got \(String(describing: state))")
            return
        }
        #expect(page.reason == .imageOnlyDocument)
        #expect(page.spineIndex == 0)
        // Nothing in it was turned away: it has nothing to draw.
        #expect(page.unsupportedFeatures.isEmpty)
        // The diagnostic counts as exactly ONE page so the reader can turn past.
        #expect(engine.totalPages >= 1)

        // pageViewController(at:)/(for:) returns the DIAGNOSTIC page VC — never
        // a placeholder that re-triggers ensure.
        let atVC = engine.pageViewController(at: 0)
        #expect(atVC is BrowserChapterFailureViewController)
        let positionVC = engine.pageViewController(for: .chapterStart(0))
        #expect(positionVC is BrowserChapterFailureViewController)

        // Session-ensure seal: exactly ONE (generation, spine) session; 100
        // position queries must not start another (the livelock loops forever
        // when placeholders keep re-ensuring).
        #expect(engine.testSessionEnsureCounts["0:0"] == 1)
        for _ in 0..<100 {
            _ = engine.pageViewController(for: .chapterStart(0))
        }
        #expect(engine.testSessionEnsureCounts["0:0"] == 1, "100 position queries must not re-ensure the session")
        #expect(engine.totalPages >= 1)

        // Reader can still move to chapter 1: preload proceeds normally.
        await engine.preloadChapter(at: 1)
        #expect(engine.choice(for: 1)?.isBrowser == true)
        #expect(engine.totalPages >= 2, "reader can turn past the diagnostic cover into chapter one")
    }

    /// Crashlytics db641b67: a large chapter's layout ran on the main thread, 3–5 s each
    /// time one opened. The chapter is a quarter of the synthetic one that reproduced it
    /// (6000 paragraphs of 40–120 words in one spine item, ~2.5 MB), to keep the suite
    /// fast. Measured on the full chapter (Debug, simulator): the main thread ran 10576 ms
    /// of the chapter's layout before, 433 ms after, against 550 ms that this test host's
    /// main thread spends in 35 s with nothing laid out.
    ///
    /// The assertion is on the main thread's CPU time, not on the longest unanswered ping:
    /// the test host's own work blocks its main thread for up to ~600 ms at random, with or
    /// without a chapter, so the ping is printed for diagnosis only.
    @Test func largeChapterLayoutDoesNotBlockMainThread() async throws {
        let big = MockBrowserLayoutResource.Chapter(title: "Volumen 23", href: "c1.xhtml",
            html: Self.largeSyntheticChapterHTML(paragraphs: 1500),
            css: ["p{text-indent:1em;margin:0 0 .5em 0;text-align:justify} h1{text-align:center}"])
        let (engine, _) = await makeEngine(chapters: [plainChapter("Start.", index: 0), big])
        let watchdog = MainThreadWatchdog()
        watchdog.start()
        let start = ContinuousClock.now
        let cpuStart = MainThreadWatchdog.mainThreadCPUSeconds()
        let outcome = await engine.preloadChapter(at: 1)
        let mainCPU = MainThreadWatchdog.mainThreadCPUSeconds() - cpuStart
        let elapsed = ContinuousClock.now - start
        let longest = watchdog.stop()
        print("⏱ largeChapter preload=\(elapsed) mainThreadCPU=\(Int(mainCPU * 1000)) ms "
              + "longestMainBlock=\(Int(longest * 1000)) ms pages=\(engine.totalPages)")
        #expect(outcome.isReady)
        #expect(engine.choice(for: 1)?.isBrowser == true)
        #expect(mainCPU < 1, "the main thread laid the chapter out")
    }

    /// The word list and paragraph lengths of the synthetic EPUB generator, with a fixed
    /// seed so every run lays out the same text.
    static func largeSyntheticChapterHTML(paragraphs: Int) -> String {
        let words = ("el la de que y en un una por con para su lo como más pero sus le ya o fue este ha sí "
            + "porque esta son entre está cuando muy sin sobre ser tiene también me hasta hay donde quien "
            + "desde todo nos durante todos uno les ni contra otros fueron ese eso había ante ellos e esto mí "
            + "antes algunos qué unos yo otro otras otra él tanto esa estos mucho quienes nada muchos cual sea "
            + "poco ella estar haber estas estaba estamos algunas algo nosotros Rudeus Eris Roxy Sylphie "
            + "espada magia ciudad camino").split(separator: " ")
        var state: UInt64 = 1
        func next(_ bound: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % UInt64(bound))
        }
        var body = ""
        for _ in 0..<paragraphs {
            let count = 40 + next(81)
            let text = (0..<count).map { _ in words[next(words.count)] }.joined(separator: " ")
            body += "<p>\(text.prefix(1).uppercased() + text.dropFirst()).</p>\n"
        }
        return "<html><head><title>Volumen 23</title></head><body><h1>Volumen 23</h1>\(body)</body></html>"
    }
}

/// Measures the longest time the main queue goes without answering. A background thread
/// posts to the main queue and waits for the answer before posting again.
final class MainThreadWatchdog: @unchecked Sendable {
    private let lock = NSLock()
    private var running = false
    private var longest: TimeInterval = 0
    private var thread: Thread?

    func start() {
        lock.withLock { running = true }
        let thread = Thread { [self] in
            while lock.withLock({ running }) {
                let answered = DispatchSemaphore(value: 0)
                let sent = CFAbsoluteTimeGetCurrent()
                DispatchQueue.main.async { answered.signal() }
                answered.wait()
                let waited = CFAbsoluteTimeGetCurrent() - sent
                lock.withLock { longest = max(longest, waited) }
                // The sampling interval between pings, not a wait for state to settle.
                Thread.sleep(forTimeInterval: 0.005)
            }
        }
        self.thread = thread
        thread.start()
    }

    /// CPU time the calling thread has run, in seconds. Call it on the main thread: the
    /// difference between two calls is the work the main thread did in between.
    static func mainThreadCPUSeconds() -> Double {
        var info = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info_data_t>.size / MemoryLayout<integer_t>.size)
        let port = pthread_mach_thread_np(pthread_self())
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                thread_info(port, thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        func seconds(_ time: time_value_t) -> Double { Double(time.seconds) + Double(time.microseconds) / 1_000_000 }
        return seconds(info.user_time) + seconds(info.system_time)
    }

    /// Stops sampling and returns the longest unanswered interval, in seconds.
    func stop() -> TimeInterval {
        lock.withLock {
            running = false
            return longest
        }
    }
}

/// 整章翻譯's translations, by paragraph.
@MainActor
private final class FixedTranslations: ReaderTranslationSource {
    private let byKey: [String: String]

    init(_ byParagraph: [String: String]) {
        byKey = Dictionary(uniqueKeysWithValues: byParagraph.map { (ReaderTranslationText.storageKey($0.key), $0.value) })
    }

    func translation(forParagraph key: String, language: AIAnswerLanguage) -> String? {
        byKey[ReaderTranslationText.storageKey(key)]
    }

    func translations(language: AIAnswerLanguage) -> [String: String] { byKey }
}
