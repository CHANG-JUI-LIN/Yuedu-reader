import Foundation
import Testing
import UIKit
import YueduCoreText
@testable import yuedu_app

/// An online book through the browser engine as the reader will open one: the engine, the
/// comment modules' wrapper (`BrowserChapterAdditions`) and `OnlineBrowserLayoutResourceAdapter`
/// over a 來源配置's cached chapters.
@Suite("Online chapters for the browser engine", .serialized)
@MainActor
struct OnlineBrowserLayoutResourceAdapterTests {
    private static let host = "plates-adapter.invalid"
    private static let chapterURL = "https://\(host)/book/7/12.html"

    private static func settings(paragraphSpacing: CGFloat = 6) -> ReaderRenderSettings {
        var settings = ReaderRenderSettings(
            theme: "paper", textColor: .black, backgroundColor: .white,
            fontSize: 17, lineHeightMultiple: 1.4, lineSpacing: 0, paragraphSpacing: paragraphSpacing,
            letterSpacing: 0, marginH: 12, marginV: 12, footerHeight: 24,
            contentInsets: UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        )
        settings.firstLineIndentEm = 2
        return settings
    }

    /// A chapter as `ChapterFetcher` caches it.
    private static func cached(_ content: String, title: String) -> String {
        """
        <!DOCTYPE html>
        <html lang="zh-Hant"><head><meta charset="utf-8" /><title>\(title)</title></head>
        <body><article id="reader-content"><h1>\(title)</h1>\(content)</article></body></html>
        """
    }

    /// A count marker as the fetcher writes one (`ReaderHTMLUtilities.rewriteReviewComments`).
    private static func review(_ count: Int) -> String {
        ReaderHTMLUtilities.rewriteReviewComments(
            #"<comment count="\#(count)" onClick="java.startBrowser('https://example.com/r?p=\#(count)','段评')"/>"#)
    }

    private static func pngData(_ size: CGSize = CGSize(width: 40, height: 30)) -> Data {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    /// A source's `imageDecode` that undoes `scrambled`.
    private static let unscramble: @Sendable (Data, String) async -> Data? = { data, _ in Data(data.map { $0 ^ 0x5A }) }
    private static func scrambled(_ data: Data) -> Data { Data(data.map { $0 ^ 0x5A }) }

    private func makeEngine(
        _ adapter: OnlineBrowserLayoutResourceAdapter, settings: ReaderRenderSettings = settings(),
        comments: (any ReaderChapterDecorationSource)? = nil
    ) async -> BrowserLayoutPageEngine {
        let additions = BrowserChapterAdditions(base: adapter, source: comments)
        let engine = BrowserLayoutPageEngine(resource: additions, settings: settings, mode: .browserAuto)
        additions.settings = { [weak engine] in engine?.renderSettings }
        adapter.settings = { [weak engine] in engine?.renderSettings }
        await engine.start(renderSize: CGSize(width: 300, height: 400), bookId: UUID().uuidString)
        return engine
    }

    // MARK: - Chapters

    @Test("a chapter is prepared once for its layout, and again when its rules or 繁簡 change")
    func preparedOncePerLayout() async throws {
        let chapters = StubOnlineChapters(["第1章 出發": Self.cached("<p>他複製了一段文字。</p>", title: "第1章 出發")])
        let rules = RuleBox()
        let adapter = OnlineBrowserLayoutResourceAdapter(provider: chapters, rules: { _ in rules.value })
        let engine = await makeEngine(adapter)
        defer { engine.cancelPendingWork() }

        #expect(engine.chapterText(forSpine: 0)?.contains("他複製了一段文字") == true)
        #expect(chapters.reads(0) >= 2, "admission and layout each read the chapter")
        #expect(adapter.testPreparationCounts[0] == 1)

        rules.value = [ReplaceRule(name: "t", pattern: "文字", replacement: "話", isRegex: false, sortOrder: 1)]
        #expect(try await adapter.chapterHTML(at: 0).contains("他複製了一段話"))
        #expect(adapter.testPreparationCounts[0] == 2)
        _ = try await adapter.chapterHTML(at: 0)
        #expect(adapter.testPreparationCounts[0] == 2, "nothing it depends on changed")

        var simplified = Self.settings()
        simplified.textConversion = .toSimplified
        engine.updateRenderSettings(simplified)
        #expect(try await adapter.chapterHTML(at: 0).contains("他复制了一段話"), "繁簡 first, then the rule as written")
        #expect(adapter.testPreparationCounts[0] == 3)
    }

    @Test("a refreshed chapter is laid out with its new text")
    func refreshedChapterIsNewText() async throws {
        let chapters = StubOnlineChapters(["第1章 出發": Self.cached("<p>舊的內容。</p>", title: "第1章 出發")])
        let adapter = OnlineBrowserLayoutResourceAdapter(provider: chapters, rules: { _ in [] })
        let engine = await makeEngine(adapter)
        defer { engine.cancelPendingWork() }
        #expect(engine.chapterText(forSpine: 0)?.contains("舊的內容") == true)

        chapters.set(0, Self.cached("<p>新的內容。</p>", title: "第1章 出發"))
        await engine.notifyChapterDataChanged(at: 0)
        let text = try #require(engine.chapterText(forSpine: 0))
        #expect(text.contains("新的內容") && !text.contains("舊的內容"), "\(text)")
    }

    @Test("a chapter not downloaded stands on 載入中, then lays out with its title when it arrives")
    func pendingChapterArrives() async throws {
        let chapters = StubOnlineChapters([
            "第1章 出發": Self.cached("<p>第一章。</p>", title: "第1章 出發"),
            "第2章 回來": nil,
        ])
        let adapter = OnlineBrowserLayoutResourceAdapter(provider: chapters, rules: { _ in [] })
        let engine = await makeEngine(adapter)
        defer { engine.cancelPendingWork() }

        #expect(await engine.preloadChapter(at: 1) == .contentUnavailable)
        #expect(engine.pageViewController(for: .chapterStart(1)) is PlaceholderPageViewController)
        chapters.set(1, Self.cached("<p>第二章到了。</p>", title: "第2章 回來"))
        #expect(await engine.notifyChapterDataAvailable(at: 1) == .laidOut)
        let text = try #require(engine.chapterText(forSpine: 1))
        #expect(text.hasPrefix("第2章") && text.contains("第二章到了"), "\(text)")
        #expect(text.components(separatedBy: "回來").count == 2, "the title once: \(text)")
    }

    @Test("a volume separator lays out as a chapter of its title")
    func volumeSeparator() async throws {
        // What `OnlineChapterContentService` serves for a chapter that is a volume's heading.
        let separator = """
        <!DOCTYPE html><html lang="zh-Hant"><head><meta charset="utf-8"></head>
        <body><section class="yd-volume-separator"><h1>第一卷 起程</h1></section></body></html>
        """
        let adapter = OnlineBrowserLayoutResourceAdapter(provider: StubOnlineChapters(["第一卷 起程": separator]),
                                                         rules: { _ in [] })
        let engine = await makeEngine(adapter)
        defer { engine.cancelPendingWork() }
        #expect(await engine.preloadChapter(at: 0) != .contentUnavailable)
        let text = try #require(engine.chapterText(forSpine: 0))
        #expect(text.contains("第一卷 起程"), "\(text)")
        #expect(text.components(separatedBy: "起程").count == 2, "the title once: \(text)")
    }

    @Test("an online book's progress is by chapter, its place in the chapter as the engine laid it out")
    func progressByChapter() async throws {
        let chapters = StubOnlineChapters([
            "第1章 出發": Self.cached("<p>\(String(repeating: "清晨的霧還沒散。", count: 60))</p>", title: "第1章 出發"),
            "第2章 回來": Self.cached("<p>第二章。</p>", title: "第2章 回來"),
        ])
        let size = CGSize(width: 300, height: 400)
        let adapter = OnlineBrowserLayoutResourceAdapter(provider: chapters, rules: { _ in [] })
        let engine = BrowserLayoutPageEngine(resource: adapter, settings: Self.settings(), mode: .browserAuto)
        adapter.settings = { [weak engine] in engine?.renderSettings }
        await engine.start(renderSize: size, bookId: UUID().uuidString)
        defer { engine.cancelPendingWork() }

        let length = try #require(engine.chapterText(forSpine: 0) as NSString?).length
        #expect(abs(engine.totalProgress(forSpine: 0, charOffset: length / 2) - 0.25) < 0.01)
        let place = engine.position(forProgress: 0.25)
        #expect(place.spineIndex == 0 && abs(place.charOffset - length / 2) <= 1, "\(place) of \(length)")
        #expect(engine.totalProgress(forSpine: 1, charOffset: 0) == 0.5)
    }

    // MARK: - What the legacy engine saved

    /// A module that puts a 段評 bubble and a 熱評 card on the chapter's second paragraph.
    private final class Comments: ReaderChapterDecorationSource {
        private(set) var asked = 0
        func placements(forSpine spineIndex: Int, title: String, paragraphs: [String]) -> ReaderCommentPlacements? {
            asked += 1
            guard let quoted = paragraphs.firstIndex(where: { $0.contains("你真的要走") }) else { return nil }
            var placements = ReaderCommentPlacements()
            placements.bubbles[quoted] = .init(count: 230, href: "ydreview://r?d=abc", title: "段評")
            placements.cards[quoted] = [.init(content: ReviewCardContent.sample(for: .hotComment), href: "ydreview://r?d=hot")]
            return placements
        }
    }

    @Test("a module's comments take no character of the chapter; its legacy string is rebuilt without them")
    func legacyTextWithoutComments() async throws {
        let html = Self.cached("<p>清晨的霧還沒散。</p><p>“你真的要走？”她問。</p>", title: "第1章 出發")
        let plainAdapter = OnlineBrowserLayoutResourceAdapter(provider: StubOnlineChapters(["第1章 出發": html]),
                                                              rules: { _ in [] })
        let plain = await makeEngine(plainAdapter)
        defer { plain.cancelPendingWork() }
        let comments = Comments()
        let adapter = OnlineBrowserLayoutResourceAdapter(provider: StubOnlineChapters(["第1章 出發": html]), rules: { _ in [] })
        let decorated = await makeEngine(adapter, comments: comments)
        defer { decorated.cancelPendingWork() }

        let layout = try #require(decorated.testLayout(for: 0))
        #expect(BrowserLayoutTestSupport.allImageFragments(layout.pages).filter(\.isAddedContent).count == 2,
                "the bubble and the card are drawn")
        let text = try #require(plain.chapterText(forSpine: 0))
        #expect(decorated.chapterText(forSpine: 0) == text)
        let legacy = try #require(try plainAdapter.legacyText(forChapter: 0, engineText: text))
        let rebuilt = try #require(try adapter.legacyText(forChapter: 0, engineText: text))
        #expect(rebuilt.text == legacy.text, "the comments' pictures are no character of the legacy string either")
        #expect(legacy.engineLength == (text as NSString).length)
        #expect(legacy.text.contains("清晨的霧還沒散。"))
        #expect(try adapter.legacyText(forChapter: 1, engineText: text) == nil, "a chapter never prepared")
    }

    @Test("an engine of its own gives a chapter's text and legacy string, the reader's engine untouched")
    func legacyChapterApart() async throws {
        let html = Self.cached("<p>清晨的霧還沒散。</p><p>“你真的要走？”她問。</p>", title: "第1章 出發")
        let adapter = OnlineBrowserLayoutResourceAdapter(provider: StubOnlineChapters(["第1章 出發": html]), rules: { _ in [] })
        let engine = await makeEngine(adapter)
        defer { engine.cancelPendingWork() }
        let text = try #require(engine.chapterText(forSpine: 0))

        let renderer = EPUBPageRenderer()
        let apart = try #require(await renderer.legacyOnlineChapter(
            contentProvider: StubOnlineChapters(["第1章 出發": html]), chapterSourceHrefs: [nil],
            renderSize: CGSize(width: 300, height: 400),
            settings: Self.settings(), spine: 0))
        #expect(apart.engineText == text)
        #expect(apart.legacy.text == (try adapter.legacyText(forChapter: 0, engineText: text))?.text)
        #expect(renderer.engine == nil, "nothing published")
        #expect(await renderer.legacyOnlineChapter(
            contentProvider: StubOnlineChapters(["第1章 出發": nil]), chapterSourceHrefs: [nil],
            renderSize: CGSize(width: 300, height: 400),
            settings: Self.settings(), spine: 0) == nil, "a chapter not downloaded")
    }

    // MARK: - Pictures

    @Test("a downloaded picture is read from disk, through the source's imageDecode, with no request")
    func offlineCopyFirst() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("online-images-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let src = "https://\(Self.host)/plates/1.png"
        try OnlineImageDiskCache(directory: directory).write(Self.scrambled(Self.pngData()), for: src)
        AdapterImageURLProtocol.reset(body: Data())
        let adapter = OnlineBrowserLayoutResourceAdapter(
            provider: StubOnlineChapters(["第1章": Self.cached("<p>圖。</p>", title: "第1章")]),
            imageDecode: Self.unscramble, imageCacheDirectory: directory,
            imageSession: AdapterImageURLProtocol.session, rules: { _ in [] }
        )

        let image = try #require(await adapter.loadImage(forChapter: 0, source: src, renderWidth: 276))
        #expect(image.size.width * image.scale == 40)
        #expect(AdapterImageURLProtocol.requests.isEmpty)
    }

    @Test("a picture not downloaded is fetched with the source's headers under its own, then decoded")
    func networkWithHeadersAndDecode() async throws {
        AdapterImageURLProtocol.reset(body: Self.scrambled(Self.pngData()))
        let adapter = OnlineBrowserLayoutResourceAdapter(
            provider: StubOnlineChapters(["第1章": Self.cached("<p>圖。</p>", title: "第1章")]),
            imageDecode: Self.unscramble,
            imageHeaders: ["User-Agent": "source-ua", "Referer": "https://source.invalid/"],
            imageSession: AdapterImageURLProtocol.session, rules: { _ in [] }
        )
        let src = OnlineImageRequestOptions.encoding(
            src: "https://\(Self.host)/plates/\(UUID().uuidString).png", headers: ["Referer": "https://own.invalid/"])

        #expect(await adapter.loadImage(forChapter: 0, source: src, renderWidth: 276) != nil)
        let request = try #require(AdapterImageURLProtocol.requests.last)
        #expect(request.userAgent == "source-ua")
        #expect(request.referer == "https://own.invalid/", "the picture's own header wins")
    }

    @Test("a relative picture is fetched from beside its chapter")
    func relativePicture() async throws {
        AdapterImageURLProtocol.reset(body: Self.pngData())
        let chapters = StubOnlineChapters(["第1章": Self.cached(#"<p><img src="../img/9.png"></p>"#, title: "第1章")],
                                          sourceHref: Self.chapterURL)
        let adapter = OnlineBrowserLayoutResourceAdapter(
            provider: chapters, imageSession: AdapterImageURLProtocol.session, rules: { _ in [] })
        let html = try await adapter.chapterHTML(at: 0)

        let images = await adapter.prefetchImages(forChapter: 0, html: html, renderWidth: 276)
        #expect(images["../img/9.png"] != nil, "keyed by the source as the chapter names it")
        #expect(AdapterImageURLProtocol.requests.map(\.url) == ["https://\(Self.host)/book/img/9.png"])
    }

    @Test("a picture alone in its paragraph stands centred, unless the source aligns the paragraph itself")
    func standalonePictureCentres() async throws {
        func picture(_ content: String, style: String = "") async throws -> CGRect {
            AdapterImageURLProtocol.reset(body: Self.pngData())
            let html = Self.cached(content, title: "第1章")
                .replacingOccurrences(of: "</head>", with: style.isEmpty ? "</head>" : "<style>\(style)</style></head>")
            let chapters = StubOnlineChapters(["第1章": html], sourceHref: Self.chapterURL)
            let adapter = OnlineBrowserLayoutResourceAdapter(
                provider: chapters, imageSession: AdapterImageURLProtocol.session, rules: { _ in [] })
            let engine = await makeEngine(adapter)
            defer { engine.cancelPendingWork() }
            let layout = try #require(engine.testLayout(for: 0))
            return try #require(BrowserLayoutTestSupport.allImageFragments(layout.pages).first).rect.rawValue
        }
        // The page is 300pt wide, its column 276pt between margins of 12.
        let plate = #"<p><img src="https://\#(Self.host)/plates/c.png"></p>"#
        let centred = try await picture("<p>上一段。</p>\(plate)<p>下一段。</p>")
        #expect(abs(centred.midX - 150) < 0.5, "the middle of the column: \(centred)")
        let aligned = try await picture("<p>上一段。</p>\(plate)", style: "p { text-align: left }")
        #expect(abs(aligned.minX - 12) < 0.5, "the source's alignment of the paragraph stands: \(aligned)")
        let inline = try await picture(#"<p>圖在文字裡<img src="https://\#(Self.host)/plates/c.png">。</p>"#)
        #expect(inline.minX > 12 + 34, "a picture in a line of text stays in it: \(inline)")
    }

    /// 起點's 第95章: the paragraph's last line was spread across the column, the illustration
    /// after it wrapped and stood right under it (`正文。<img></div>`).
    @Test("an illustration in a paragraph's text stands on its own, and the text before it ends as a paragraph does", arguments: [
        "<div>末段的最後一行文字比一整行還要長一些。IMG</div>",
        "<p>末段的最後一行文字比一整行還要長一些。IMG圖後的文字。</p>",
        "<p>末段的最後一行文字比一整行還要長一些。<span><b>IMG</b></span></p>",
        "<p><span>末段的最後一行文字比一整行還要長一些。IMG</span></p>",
        #"<p>末段的最後一行文字比一整行還要長一些。<a href="https://example.com/">IMG</a></p>"#,
    ], [CGFloat(0), 6])
    func illustrationInTextStandsAlone(shape: String, spacing: CGFloat) async throws {
        AdapterImageURLProtocol.reset(body: Self.pngData(CGSize(width: 600, height: 200)))
        func layout(_ picture: String) async throws -> (lines: [CGRect], image: CGRect?, after: CGRect, text: String) {
            let html = Self.cached(shape.replacingOccurrences(of: "IMG", with: picture) + "<p>下一段。</p>", title: "第1章")
            let engine = await makeEngine(
                OnlineBrowserLayoutResourceAdapter(
                    provider: StubOnlineChapters(["第1章": html], sourceHref: Self.chapterURL),
                    imageSession: AdapterImageURLProtocol.session, rules: { _ in [] }),
                settings: Self.settings(paragraphSpacing: spacing))
            defer { engine.cancelPendingWork() }
            let layout = try #require(engine.testLayout(for: 0))
            let text = layout.sourceText as NSString
            func rects(_ words: String) -> [CGRect] {
                BrowserLayoutTestSupport.allTextFragments(layout.pages)
                    .filter { NSIntersectionRange($0.sourceRange, text.range(of: words)).length > 0 }.map(\.rect.rawValue)
            }
            return (rects("末段的最後一行文字比一整行還要長一些。"),
                    BrowserLayoutTestSupport.allImageFragments(layout.pages).first?.rect.rawValue,
                    try #require(rects(shape.contains("圖後") ? "圖後的文字" : "下一段").first), layout.sourceText)
        }
        let plain = try await layout("")
        let illustrated = try await layout(#"<img src="https://\#(Self.host)/plates/wide.png">"#)
        let image = try #require(illustrated.image)
        let last = try #require(illustrated.lines.last), plainLast = try #require(plain.lines.last)
        #expect(plain.lines.count == illustrated.lines.count && illustrated.lines.count > 1)
        if !shape.contains("圖後") {
            #expect(abs(last.width - plainLast.width) < 1, "not spread: \(last) \(plainLast)")
        }
        #expect(last.width < 200, "not spread across the 276pt column: \(last)")
        #expect(abs(image.minX - 12) < 0.5 && abs(image.width - 276) < 0.5, "\(image)")
        #expect(abs(image.minY - last.maxY - spacing) < 0.6, "段距 over it: \(last) \(image)")
        #expect(abs(illustrated.after.minY - image.maxY - spacing) < 0.6, "段距 under it: \(image) \(illustrated.after)")
        // A picture is one character wherever it stands: no saved position moves.
        #expect(illustrated.text.filter { $0 == "\u{FFFC}" }.count == 1, "\(illustrated.text)")
    }

    /// 《开局到账一个亿》 第1章 (FB-376): an illustration as wide as the column started at the first-line
    /// indent and ran off the page's right edge. `BUB` is the paragraph's 段評.
    @Test("an illustration beside a 段評 bubble stays in the column, and the bubble still opens", arguments: [
        "<p>IMGBUB</p>", "<p>BUBIMG</p>", "<p>IMG<br>BUB</p>", "<p>BUB<br>IMG</p>",
        "<p>IMG圖說。BUB</p>", "<p>IMG<br>圖說。BUB</p>", "<p><span>IMG</span>BUB</p>",
    ], ["", #" style="max-width:100%""#, #" style="width:100%; height:auto""#, #" style="width:1080px""#])
    func illustrationBesideBubble(shape: String, attributes: String) async throws {
        let svg = #"<svg width="60" height="40" viewBox="0 0 60 40" xmlns="http://www.w3.org/2000/svg"><rect width="60" height="40"/></svg>"#
        let source = "data:image/svg+xml;base64," + Data(svg.utf8).base64EncodedString()
        let drawn = #"<a href="ydreview://r?d=b" class="yd-review-image"><img data-yd-imgstyle="TEXT" src="\#(source)"></a>"#
        for bubble in [Self.review(9), drawn] {
            AdapterImageURLProtocol.reset(body: Self.pngData(CGSize(width: 600, height: 200)))
            let picture = #"<img src="https://\#(Self.host)/plates/wide.png"\#(attributes)>"#
            let html = Self.cached("<p>上一段。</p>" + shape.replacingOccurrences(of: "IMG", with: picture)
                .replacingOccurrences(of: "BUB", with: bubble) + "<p>下一段。</p>", title: "第1章")
            let engine = await makeEngine(OnlineBrowserLayoutResourceAdapter(
                provider: StubOnlineChapters(["第1章": html], sourceHref: Self.chapterURL),
                imageSession: AdapterImageURLProtocol.session, rules: { _ in [] }))
            defer { engine.cancelPendingWork() }
            let layout = try #require(engine.testLayout(for: 0))
            let images = BrowserLayoutTestSupport.allImageFragments(layout.pages)
            // The page is 300pt wide, its column 276pt between margins of 12.
            let illustration = try #require(images.first { $0.source.hasSuffix("wide.png") }).rect.rawValue
            #expect(abs(illustration.minX - 12) < 0.5 && abs(illustration.width - 276) < 0.5, "\(illustration)")
            let mark = try #require(images.first { $0.linkTarget?.hasPrefix("ydreview://") == true })
            let rect = mark.rect.rawValue
            #expect(mark.image != nil && rect.width > 5 && rect.minX >= 11.5 && rect.maxX <= 288.5, "\(rect)")
            #expect(!rect.intersects(illustration.insetBy(dx: 1, dy: 1)), "\(rect) \(illustration)")
        }
    }

    /// Scrolling lays a chapter out on a path of its own; vertical writing on another still.
    @Test("an illustration in a paragraph's text stands on its own when scrolling", arguments: [
        ReaderWritingMode.horizontal, .verticalRTL,
    ])
    func illustrationInTextStandsAloneScrolling(writingMode: ReaderWritingMode) async throws {
        AdapterImageURLProtocol.reset(body: Self.pngData(CGSize(width: 600, height: 200)))
        let html = Self.cached(#"<p>末段的最後一行文字比一整行還要長一些。<img src="https://\#(Self.host)/plates/wide.png"></p><p>下一段。</p>"#,
                               title: "第1章")
        var settings = Self.settings()
        settings.writingMode = writingMode
        let adapter = OnlineBrowserLayoutResourceAdapter(
            provider: StubOnlineChapters(["第1章": html], sourceHref: Self.chapterURL),
            imageSession: AdapterImageURLProtocol.session, rules: { _ in [] })
        adapter.settings = { settings }
        let size = CGSize(width: 276, height: 276) // two lines either way
        let (_, engine) = await ScrollTestSupport.engines(adapter, settings: settings, renderSize: size)
        defer { engine.cancelPendingWork() }
        let chapter = try await engine.makeScrollChapter(at: 0, settings: settings, contentSize: size)
        let text = chapter.document.sourceText as NSString
        let paragraph = text.range(of: "末段的最後一行文字比一整行還要長一些。")
        var lines: [CGRect] = [], picture: CGRect?
        for item in chapter.document.items(in: CGRect(x: -4000, y: -4000, width: 8000, height: 8000)).items {
            switch item {
            case .text(let line) where NSIntersectionRange(line.sourceRange, paragraph).length > 0:
                lines.append(line.rect.rawValue)
            case .image(let item): picture = item.rect.rawValue
            default: break
            }
        }
        let image = try #require(picture)
        let vertical = writingMode.isVertical
        let last = try #require(vertical ? lines.min { $0.minX < $1.minX } : lines.max { $0.minY < $1.minY })
        #expect((vertical ? last.height : last.width) < 200, "not spread: \(last)")
        #expect((vertical ? last.minX - image.maxX : image.minY - last.maxY) > 5.4, "段距 between them: \(last) \(image)")
    }

    /// Whether a picture stands on its own is known once it has loaded; where the chapter's text
    /// stands must not depend on it, or a bookmark moves (`BrowserLayoutPageEngine.chapterSource`).
    /// `*` is the picture.
    @Test("a chapter's text is the same with its illustration loaded, failed, and before either", arguments: [
        ("<p>甲* <b>乙</b></p>", "甲* 乙"),
        ("<p>甲 *<i> </i><b>乙</b></p>", "甲 * 乙"),
        ("<p>甲<a href=\"https://example.com/\"> * </a>乙</p>", "甲 * 乙"),
        ("<p>* <b>乙</b></p>", "* 乙"),
        ("<p>甲 * 乙</p>", "甲 * 乙"),
        ("<p>甲<br>* <br>乙</p>", "甲\n*\n 乙"),
        ("<p>* <br>乙</p>", "*\n 乙"),
        // Nothing on either side to join: dropped.
        ("<p>* * 乙</p>", "** 乙"),
        // No text after it to join: the space goes before the picture.
        ("<p>甲* </p>", "甲 *"),
        ("<p>甲 * </p>", "甲  *"),
        ("<p>甲* * <b>乙</b></p>", "甲 ** 乙"),
        ("<p><span>甲*\n</span>\n</p>", "甲  *"),
        // Blank to a reader, but text to the engine.
        ("<p>甲*\u{3000}<b>乙</b></p>", "甲*\u{3000}乙"),
        // White space the source keeps, and text it hides.
        ("<pre>甲*\n    <b>乙</b></pre>", "甲*\n    乙"),
        ("<p style=\"white-space:pre-wrap\">甲*\n  <b>乙</b></p>", "甲*\n  乙"),
        ("<p class=\"kept\">甲*\n  <b>乙</b></p>", "甲*\n  乙"),
        ("<p>甲*<span style=\"display:none\"> </span>乙</p>", "甲*乙"),
        ("<p>甲*<span class=\"gone\"> </span>乙</p>", "甲*乙"),
        ("<p>甲*<span hidden> </span>乙</p>", "甲*乙"),
        ("<p>甲* <span class=\"gone\">丙</span><b>乙</b></p>", "甲* 乙"),
        ("<p>甲* <ruby>乙<rt>yi</rt></ruby></p>", "甲 *乙"),
    ])
    func illustrationKeepsTheText(shape: String, expected: String) async throws {
        let html = Self.cached(shape.replacingOccurrences(of: "*", with: #"<img src="https://\#(Self.host)/plates/wide.png">"#)
            + "<p>下一段。</p>", title: "第1章")
            .replacingOccurrences(of: "</head>", with: "<style>.kept { white-space: pre } .gone { display: none }</style></head>")
        func adapter() -> OnlineBrowserLayoutResourceAdapter {
            OnlineBrowserLayoutResourceAdapter(
                provider: StubOnlineChapters(["第1章": html], sourceHref: Self.chapterURL),
                imageSession: AdapterImageURLProtocol.session, rules: { _ in [] })
        }
        func laidOut(_ body: Data) async throws -> (text: String, offsets: [Int]) {
            AdapterImageURLProtocol.reset(body: body)
            let engine = await makeEngine(adapter())
            defer { engine.cancelPendingWork() }
            let layout = try #require(engine.testLayout(for: 0))
            return (layout.sourceText, layout.pictureOffsets.offsets)
        }
        let loaded = try await laidOut(Self.pngData(CGSize(width: 600, height: 200)))
        let failed = try await laidOut(Data())
        let reader = BrowserLayoutPageEngine(resource: adapter(), settings: Self.settings(), mode: .browserAuto)
        defer { reader.cancelPendingWork() }
        let source = try #require(await reader.chapterSource(forSpine: 0, renderSize: CGSize(width: 300, height: 400)))
        #expect(loaded.text.contains(expected.replacingOccurrences(of: "*", with: "\u{FFFC}") + "下一段"), "\(loaded.text.debugDescription)")
        #expect(failed.text == loaded.text && source.text == loaded.text,
                "\(loaded.text.debugDescription) \(failed.text.debugDescription) \(source.text.debugDescription)")
        #expect(failed.offsets == loaded.offsets && source.pictures.offsets == loaded.offsets)
    }

    /// An emoji is often a large file its source's stylesheet draws at the text's size.
    @Test("a picture the source's stylesheet sizes for the text stays in its line; one it fits to the column does not", arguments: [
        (".emoji { width: 1em; height: 1em }", true),
        ("p img.emoji { max-height: 20px }", true),
        ("IMG.emoji { DISPLAY: INLINE-BLOCK }", true),
        ("img { width: 300px } .emoji { width: 24px !important } .emoji { width: 200px }", true),
        ("img { max-width: 100%; height: auto }", false),
        ("img { width: 1em } .emoji { width: 100% }", false),
        (".other { width: 1em }", false),
        // The page is 300 × 400 with its margins, 276 wide without them.
        (".emoji { width: 1em } @media (min-width: 290px) { .emoji { width: 100% } }", false),
        (".emoji { width: 1em } @media (min-width: 310px) { .emoji { width: 100% } }", true),
    ])
    func stylesheetSizedPicture(css: String, staysInLine: Bool) async throws {
        AdapterImageURLProtocol.reset(body: Self.pngData(CGSize(width: 128, height: 128)))
        let html = Self.cached(#"<p>字<img class="emoji" src="https://\#(Self.host)/plates/e.png">後。</p>"#, title: "第1章")
            .replacingOccurrences(of: "</head>", with: "<style>\(css)</style></head>")
        let engine = await makeEngine(OnlineBrowserLayoutResourceAdapter(
            provider: StubOnlineChapters(["第1章": html], sourceHref: Self.chapterURL),
            imageSession: AdapterImageURLProtocol.session, rules: { _ in [] }))
        defer { engine.cancelPendingWork() }
        let layout = try #require(engine.testLayout(for: 0))
        let image = try #require(BrowserLayoutTestSupport.allImageFragments(layout.pages).first).rect.rawValue
        let after = try #require(BrowserLayoutTestSupport.allTextFragments(layout.pages)
            .first { (layout.sourceText as NSString).substring(with: $0.sourceRange).contains("後") }).rect.rawValue
        #expect((after.minY < image.maxY) == staysInLine, "\(image) \(after)")
    }

    @Test("a picture sized for the text stays in its line", arguments: [
        (CGSize(width: 79, height: 79), ""), (CGSize(width: 600, height: 600), #" width="20" height="20""#),
        (CGSize(width: 600, height: 600), #" style="width:1em""#),
    ])
    func smallPictureStaysInLine(size: CGSize, attributes: String) async throws {
        AdapterImageURLProtocol.reset(body: Self.pngData(size))
        let html = Self.cached(#"<p>字<img src="https://\#(Self.host)/plates/s.png"\#(attributes)>後。</p>"#, title: "第1章")
        let engine = await makeEngine(OnlineBrowserLayoutResourceAdapter(
            provider: StubOnlineChapters(["第1章": html], sourceHref: Self.chapterURL),
            imageSession: AdapterImageURLProtocol.session, rules: { _ in [] }))
        defer { engine.cancelPendingWork() }
        let layout = try #require(engine.testLayout(for: 0))
        let image = try #require(BrowserLayoutTestSupport.allImageFragments(layout.pages).first).rect.rawValue
        let after = try #require(BrowserLayoutTestSupport.allTextFragments(layout.pages)
            .first { (layout.sourceText as NSString).substring(with: $0.sourceRange).contains("後") }).rect.rawValue
        #expect(after.minX >= image.maxX - 1 && after.minY < image.maxY, "\(image) \(after)")
    }

    /// 作者說 stood two characters in and ran off the page's right edge (3.0.4): the source's card
    /// opened nothing, or named no style, so the first-line indent moved a card as wide as the
    /// column.
    @Test("a source's card as wide as the column stays in it, however the source writes it", arguments: [
        #"CARD{"style":"FULL","type":"qd"}"#,
        #"CARD{"style":"FULL","type":"qd"}|CARD{"style":"FULL","click":"showCmt('1','2','3',123,'dp')"}"#,
        #"CARD{"style":"FULL","type":"qd"}|CARD{"style":"FULL","type":"qd"}"#,
        #"CARD{"type":"qd","click":"showCmt('1','2','3',123,'dp')"}"#,
        #"末段。|CARD{"style":"FULL","type":"qd"}"#,
        // In an inline element, in a paragraph the source indents, and beside what cannot be seen.
        #"<span>|CARD{"style":"FULL","type":"qd"}|</span>"#,
        #"<span>|CARD{"style":"FULL","click":"showCmt('1','2','3',123,'dp')"}|</span>"#,
        #"<p style="text-indent:2em">|CARD{"type":"qd"}|</p>"#,
        #"CARD{"type":"qd"}|<span></span>"#,
        "CARD{\"type\":\"qd\"}|\u{FEFF}",
        #"CARD{"type":"qd"}|末段。"#,
    ], ["", "\n"])
    func sourceCardsStayInTheColumn(shape: String, separator: String) async throws {
        let svg = #"<svg width="1080" height="424" viewBox="0 0 1080 424" xmlns="http://www.w3.org/2000/svg"><rect width="1080" height="424" fill="gray"/><text x="60" y="70" font-size="44">作家說</text><text x="60" y="160" font-size="40">你不投我不催</text></svg>"#
        let source = "data:image/svg+xml;base64," + Data(svg.utf8).base64EncodedString()
        let parts = shape.components(separatedBy: "|").map { part in
            part.hasPrefix("CARD") ? "<img src=\"\(source),\(part.dropFirst(4))\">" : part
        }
        let raw = "第一段。\n第二段。\n" + parts.joined(separator: separator)
        let html = await ChapterFetcher.shared.buildRenderableNormalizedHTML(
            title: "第1章", plainTextContent: "第一段。\n第二段。", rawHTMLContent: raw,
            reviewContext: ReaderHTMLUtilities.LegadoReviewContext(
                sourceName: "起点", sourceURL: "https://m.qidian.com"))
        // As fetched now, and as chapters cached before the FULL mark was kept.
        for html in [html, html.replacingOccurrences(of: #" data-yd-imgstyle="full""#, with: "")] {
            try await expectCardsInColumn(html, count: parts.count { $0.hasPrefix("<img") })
        }
    }

    /// How a comment card gets into a chapter: 起點 qimo's iOS and Android markup, a card that
    /// opens nothing, a module's.
    enum CardOrigin: String, CaseIterable { case sourceIOS, sourceAndroid, opensNothing, module }

    private final class CardUnderSecondParagraph: ReaderChapterDecorationSource {
        func placements(forSpine spineIndex: Int, title: String, paragraphs: [String]) -> ReaderCommentPlacements? {
            guard let position = paragraphs.firstIndex(where: { $0.contains("乙段") }) else { return nil }
            var placements = ReaderCommentPlacements()
            placements.cards[position] = [.init(content: ReviewCardContent.sample(for: .hotComment), href: "ydreview://r?d=hot")]
            return placements
        }
    }

    /// 起點 hangs a 熱評 from the line it comments on, its tail touching the line, 段距 under it
    /// (maintainer's screenshot, 2026-12-27). It stood 段距 and half an em under the paragraph.
    @Test("a 熱評 hangs from its paragraph's last line, 段距 over the next paragraph", arguments: CardOrigin.allCases)
    func hotCommentHangsFromItsParagraph(_ origin: CardOrigin) async throws {
        let svg = ##"<svg width="1000" height="140" viewBox="0 0 1000 140" xmlns="http://www.w3.org/2000/svg"><rect width="1000" height="140" fill="gray"/><text x="102" y="84" font-size="32">神评论</text><text x="196" y="84" font-size="40">哈哈哈</text></svg>"##
        let source = "data:image/svg+xml;base64," + Data(svg.utf8).base64EncodedString()
        let raw = switch origin {
        case .sourceIOS:
            "<div rs-native>乙段。\n<img src=\"\(source)\" onClick=\"java.startBrowser('https://example.com/r','起点段评')\"/></div>\n<div rs-native>丙段。</div>\n<div rs-native>丁段。</div>"
        case .sourceAndroid:
            "乙段。\n<img src=\"\(source),{\"style\":\"FULL\",\"type\":\"god\",\"click\":\"showQdCmt('1','2','3','4')\"}\">\n丙段。\n丁段。"
        case .opensNothing:
            "乙段。\n<img src=\"\(source),{\"style\":\"FULL\",\"type\":\"qd\"}\">\n丙段。\n丁段。"
        case .module:
            "乙段。\n丙段。\n丁段。"
        }
        let html = await ChapterFetcher.shared.buildRenderableNormalizedHTML(
            title: "第1章", plainTextContent: "乙段。\n丙段。\n丁段。", rawHTMLContent: raw,
            reviewContext: ReaderHTMLUtilities.LegadoReviewContext(sourceName: "起点", sourceURL: "https://m.qidian.com"))

        /// From the card to the baselines around it, and between two paragraphs with no card.
        func gaps(_ spacing: CGFloat) async throws -> (above: CGFloat, below: CGFloat, paragraphs: CGFloat) {
            let engine = await makeEngine(
                OnlineBrowserLayoutResourceAdapter(provider: StubOnlineChapters(["第1章": html]), rules: { _ in [] }),
                settings: Self.settings(paragraphSpacing: spacing),
                comments: origin == .module ? CardUnderSecondParagraph() : nil)
            defer { engine.cancelPendingWork() }
            let layout = try #require(engine.testLayout(for: 0))
            let baselines = try ["乙段", "丙段", "丁段"].map { text in
                let range = (layout.sourceText as NSString).range(of: text)
                return try #require(BrowserLayoutTestSupport.allTextFragments(layout.pages)
                    .first { NSIntersectionRange($0.sourceRange, range).length > 0 }).baselineY
            }
            let card = try #require(BrowserLayoutTestSupport.allImageFragments(layout.pages).first).rect.rawValue
            return (card.minY - baselines[0], baselines[1] - card.maxY, baselines[2] - baselines[1])
        }
        let none = try await gaps(0), six = try await gaps(6)
        #expect(abs(none.above + none.below - none.paragraphs) < 0.1, "no 段距, no gap: \(none)")
        #expect(abs(six.above - none.above) < 0.1, "no 段距 over the card: \(none) \(six)")
        #expect(abs(six.below - none.below - 6) < 0.1, "段距 under the card: \(none) \(six)")
    }

    /// A template's `margin: 8px 0` is drawn into the card's picture: 8pt more over the card's tail.
    @Test("a card's picture has no blank rows over or under it, its glass moved with it")
    func cardPictureHasNoBlankEdges() throws {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 2
        let card = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 60), format: format).image { context in
            UIColor.gray.setFill()
            context.fill(CGRect(x: 0, y: 8, width: 100, height: 40))
        }
        let cut = ReviewCardRaster.withoutBlankEdges(card)
        #expect(cut.size == CGSize(width: 100, height: 40) && cut.scale == 2, "\(cut.size)")

        let panel = ReviewCardGlassPanel(rect: CGRect(x: 0, y: 6, width: 100, height: 48), cornerRadius: 10)
        let glass = try #require(ReviewCardImage(image: card, glassPanels: [panel], isNight: true))
        let cutGlass = try #require(ReviewCardRaster.withoutBlankEdges(glass) as? ReviewCardImage)
        #expect(cutGlass.size.height == 48 && cutGlass.isNight)
        #expect(cutGlass.glassPanels == [ReviewCardGlassPanel(rect: CGRect(x: 0, y: 0, width: 100, height: 48), cornerRadius: 10)])
    }

    /// Every place on a page: a card that starts a page starts at its top, never over it.
    @Test("a 熱評 that a page break parts from its paragraph stays on the page")
    func hotCommentAfterPageBreak() async throws {
        let svg = ##"<svg width="1000" height="300" viewBox="0 0 1000 300" xmlns="http://www.w3.org/2000/svg"><rect width="1000" height="300" fill="gray"/><text x="102" y="84" font-size="32">神评论</text><text x="196" y="84" font-size="40">哈哈哈</text></svg>"##
        let source = "data:image/svg+xml;base64," + Data(svg.utf8).base64EncodedString()
        var startedPages = 0
        for lines in 4...14 {
            let fill = (0..<lines).map { "<p>第\($0)段。</p>" }.joined()
            let html = Self.cached(fill + #"<div>乙段。<a href="ydreview://r?d=b" class="yd-review-image" data-yd-review-style="full"><img src="\#(source)"></a></div><p>丙段。</p>"#, title: "第1章")
            let engine = await makeEngine(
                OnlineBrowserLayoutResourceAdapter(provider: StubOnlineChapters(["第1章": html]), rules: { _ in [] }),
                settings: Self.settings(paragraphSpacing: 14))
            defer { engine.cancelPendingWork() }
            let layout = try #require(engine.testLayout(for: 0))
            let page = try #require(layout.pages.first { !BrowserLayoutTestSupport.allImageFragments([$0]).isEmpty })
            let card = try #require(BrowserLayoutTestSupport.allImageFragments([page]).first).rect.rawValue
            #expect(card.minY >= 11.9 && card.maxY <= 388.1, "\(lines) paragraphs: \(card)")
            let above = BrowserLayoutTestSupport.allTextFragments([page]).map(\.rect.rawValue).filter { $0.minY < card.minY }
            if let last = above.map(\.maxY).max() {
                #expect(abs(card.minY - last) < 0.6, "\(lines) paragraphs: under its line: \(last) \(card)")
            } else {
                startedPages += 1
            }
        }
        #expect(startedPages > 0, "no page break fell before the card")
    }

    /// 本章說 is the chapter's, though Android's source writes it into the last paragraph.
    @Test("a card about the chapter keeps 段距 from the last paragraph")
    func chapterCardKeepsParagraphSpacing() async throws {
        let svg = ##"<svg width="1000" height="300" viewBox="0 0 1000 300" xmlns="http://www.w3.org/2000/svg"><rect width="1000" height="300" fill="gray"/><text x="40" y="60" font-size="40">本章说</text><text x="40" y="140" font-size="32" font-weight="bold">書友</text><text x="40" y="200" font-size="36">哈哈哈</text></svg>"##
        let source = "data:image/svg+xml;base64," + Data(svg.utf8).base64EncodedString()
        let card = #"<a href="ydreview://r?d=b" class="yd-review-image" data-yd-review-style="full"><img src="\#(source)"></a>"#
        for shape in ["<p>乙段。\(card)</p>", "<p>乙段。</p><p>\(card)</p>", "<p>乙段。</p>\(card)"] {
            let engine = await makeEngine(
                OnlineBrowserLayoutResourceAdapter(
                    provider: StubOnlineChapters(["第1章": Self.cached(shape, title: "第1章")]), rules: { _ in [] }))
            defer { engine.cancelPendingWork() }
            let layout = try #require(engine.testLayout(for: 0))
            let image = try #require(BrowserLayoutTestSupport.allImageFragments(layout.pages).first).rect.rawValue
            let line = try #require(BrowserLayoutTestSupport.allTextFragments(layout.pages).map(\.rect.rawValue.maxY).max())
            #expect(abs(image.minY - line - 6) < 0.6, "\(shape.prefix(20)): \(line) \(image)")
        }
    }

    @Test("a card in an element its source hides stays hidden", arguments: [
        #"style="display: none""#, "hidden",
    ])
    func hiddenCardStaysHidden(_ hiding: String) async throws {
        let svg = #"<svg width="1080" height="424" viewBox="0 0 1080 424" xmlns="http://www.w3.org/2000/svg"><rect width="1080" height="424" fill="gray"/></svg>"#
        let source = "data:image/svg+xml;base64," + Data(svg.utf8).base64EncodedString()
        try await expectCardsInColumn(
            Self.cached(#"<p>第一段。<span \#(hiding)><b><img data-yd-imgstyle="full" src="\#(source)"></b></span></p>"#,
                        title: "第1章"),
            count: 0)
    }

    private func expectCardsInColumn(_ html: String, count: Int) async throws {
        let adapter = OnlineBrowserLayoutResourceAdapter(
            provider: StubOnlineChapters(["第1章": html]), rules: { _ in [] })
        let engine = await makeEngine(adapter)
        defer { engine.cancelPendingWork() }
        let layout = try #require(engine.testLayout(for: 0))
        let cards = BrowserLayoutTestSupport.allImageFragments(layout.pages).map(\.rect.rawValue)
        #expect(cards.count == count, "\(html)")
        // The page is 300pt wide, its column 276pt between margins of 12.
        for card in cards {
            #expect(card.minX >= 11.5 && card.maxX <= 288.5, "\(card) in \(html.suffix(900))")
        }
    }

    /// The bubbles a chapter can carry: a picture as it is, blank under it or not, the reader's
    /// own count badge, and a source's bubble the reader recognises.
    enum Bubble: String, CaseIterable { case picture, blankUnder, badge, recognized }

    /// 起點's wide bubble stood on the baseline, above the text's middle, and made its line taller.
    @Test("a 段評 bubble is centred on its line's text and leaves the line's height alone", arguments: Bubble.allCases)
    func bubbleCentredOnText(_ kind: Bubble) async throws {
        func picture(_ svg: String) -> String {
            let source = "data:image/svg+xml;base64," + Data(svg.utf8).base64EncodedString()
            return #"<a href="ydreview://r?d=b" class="yd-review-image"><img data-yd-imgstyle="TEXT" src="\#(source)"></a>"#
        }
        let bubble = switch kind {
        case .picture: picture(#"<svg width="60" height="40" viewBox="0 0 60 40" xmlns="http://www.w3.org/2000/svg"><rect width="60" height="40"/></svg>"#)
        case .blankUnder: picture(#"<svg width="60" height="49" viewBox="0 0 60 49" xmlns="http://www.w3.org/2000/svg"><rect width="60" height="40"/></svg>"#)
        case .badge: Self.review(9)
        case .recognized: picture(##"<svg xmlns="http://www.w3.org/2000/svg" width="32" height="32" viewBox="0 0 32 32"><path d="M2 2 H30 V24 H12 L6 30 V24 H2 Z" fill="#FFFFFF" stroke="#999999"/><text x="16" y="17" font-size="10" text-anchor="middle">12</text></svg>"##)
        }
        func lines(_ mark: String) async throws -> (BrowserChapterLayout, [CGFloat]) {
            let html = Self.cached("<p>第一段。\(mark)</p><p>第二段。</p>", title: "第1章")
            let engine = await makeEngine(OnlineBrowserLayoutResourceAdapter(
                provider: StubOnlineChapters(["第1章": html]), rules: { _ in [] }))
            defer { engine.cancelPendingWork() }
            let layout = try #require(engine.testLayout(for: 0))
            return (layout, try ["第一段", "第二段"].map { text in
                let range = (layout.sourceText as NSString).range(of: text)
                return try #require(BrowserLayoutTestSupport.allTextFragments(layout.pages)
                    .first { NSIntersectionRange($0.sourceRange, range).length > 0 }).baselineY
            })
        }
        let (layout, with) = try await lines(bubble)
        let (_, without) = try await lines("")
        #expect(abs((with[1] - with[0]) - (without[1] - without[0])) < 0.1, "\(with) \(without)")
        let fragment = try #require(BrowserLayoutTestSupport.allImageFragments(layout.pages).first)
        let rect = fragment.rect.rawValue
        // The middle of the rows something is drawn in, read off the picture that is on the page.
        let rows = try Self.drawnRows(try #require(fragment.image))
        let middle = rect.minY + rect.height * (rows.lowerBound + rows.upperBound) / 2
        #expect(abs((with[0] - middle) - 17 * BrowserAddedPicture.textMiddle) < 0.6,
                "\(rect) rows \(rows) baseline \(with[0])")
    }

    /// The part of `image`'s height, from its top, that something visible is drawn in.
    private static func drawnRows(_ image: UIImage) throws -> ClosedRange<CGFloat> {
        let width = 60, height = 400
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = try #require(CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(try #require(image.cgImage), in: CGRect(x: 0, y: 0, width: width, height: height))
        let rows = (0..<height).filter { row in (0..<width).contains { pixels[(row * width + $0) * 4 + 3] > 25 } }
        return CGFloat(try #require(rows.first)) / CGFloat(height)...CGFloat(try #require(rows.last) + 1) / CGFloat(height)
    }

    // MARK: - Title designs

    @Test("進階樣式 design: drawn in a picture the title starts with, the title's text kept and taking no room")
    func titleDesign() async throws {
        func designed(bottom: CGFloat, spacing: CGFloat = 6,
                      _ configure: (inout ReaderRenderSettings) -> Void = { _ in })
            async throws -> (OnlineBrowserLayoutResourceAdapter, BrowserChapterLayout) {
            var settings = Self.settings(paragraphSpacing: spacing)
            settings.chapterTitleStyle.advancedCSSEnabled = true
            settings.chapterTitleStyle.design = .default
            settings.chapterTitleStyle.topSpacing = 16
            settings.chapterTitleStyle.bottomSpacing = bottom
            configure(&settings)
            let chapters = StubOnlineChapters(["第1章 出發": Self.cached("<p>正文。</p>", title: "第1章 出發")])
            let adapter = OnlineBrowserLayoutResourceAdapter(provider: chapters, rules: { _ in [] })
            let engine = await makeEngine(adapter, settings: settings)
            defer { engine.cancelPendingWork() }
            return (adapter, try #require(engine.testLayout(for: 0)))
        }
        func art(_ layout: BrowserChapterLayout) throws -> ImageFragment {
            try #require(BrowserLayoutTestSupport.allImageFragments(layout.pages)
                .first { $0.source == BrowserAddedPicture.chapterTitleName })
        }
        func text(_ string: String, in layout: BrowserChapterLayout) throws -> TextFragment {
            let range = (layout.sourceText as NSString).range(of: string)
            return try #require(BrowserLayoutTestSupport.allTextFragments(layout.pages)
                .first { NSIntersectionRange($0.sourceRange, range).length > 0 })
        }

        let (adapter, layout) = try await designed(bottom: 24)
        #expect(layout.sourceText.hasPrefix("第1章 出發"), "the title's text is the chapter's: \(layout.sourceText)")
        let picture = try art(layout)
        #expect(picture.isAddedContent && picture.image is ChapterTitleArtImage)
        // The page is 300pt wide, its column 276pt between margins of 12; the design is 112 high.
        #expect(abs(picture.documentRect.width - 276) < 0.5 && abs(picture.documentRect.height - 112) < 0.5,
                "\(picture.documentRect)")
        #expect(abs(picture.documentRect.minY - 16) < 0.5, "上距 above it: \(picture.documentRect)")
        let hidden = try text("出發", in: layout)
        #expect(hidden.documentRect.height < 2 && hidden.color.cgColor.alpha == 0, "\(hidden.documentRect)")
        #expect(adapter.drawsInThemeColors(forChapter: 0))

        func under(_ layout: BrowserChapterLayout) throws -> CGFloat {
            try text("正文", in: layout).documentRect.minY - art(layout).documentRect.maxY
        }
        let gap = try under(layout)
        #expect(abs(try under(try await designed(bottom: 74).1) - gap - 50) < 0.5, "下距 under it")
        #expect(abs(try under(try await designed(bottom: 24, spacing: 20).1) - gap) < 0.5, "段距 does not reach it")

        // The picture paints the design, not its one transparent pixel.
        let image = try #require(picture.image)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let drawn = UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
        let pixels = try #require(drawn.cgImage?.dataProvider?.data as Data?)
        #expect(stride(from: 3, to: pixels.count, by: 4).contains { pixels[$0] > 0 }, "something is drawn")
    }

    @Test("進階樣式 design: a theme change draws it again in the dark style; vertical text turns its canvas")
    func titleDesignFollowsThemeAndWritingMode() async throws {
        func designed(_ configure: (inout ReaderRenderSettings) -> Void = { _ in })
            -> (OnlineBrowserLayoutResourceAdapter, ReaderRenderSettings) {
            var settings = Self.settings()
            settings.chapterTitleStyle.advancedCSSEnabled = true
            settings.chapterTitleStyle.design = .default
            configure(&settings)
            let chapters = StubOnlineChapters(["第1章 出發": Self.cached("<p>正文。</p>", title: "第1章 出發")])
            return (OnlineBrowserLayoutResourceAdapter(provider: chapters, rules: { _ in [] }), settings)
        }
        func art(_ engine: BrowserLayoutPageEngine) throws -> ImageFragment {
            let layout = try #require(engine.testLayout(for: 0))
            return try #require(BrowserLayoutTestSupport.allImageFragments(layout.pages)
                .first { $0.source == BrowserAddedPicture.chapterTitleName })
        }

        let (adapter, settings) = designed()
        let engine = await makeEngine(adapter, settings: settings)
        defer { engine.cancelPendingWork() }
        let day = try #require((try art(engine).image as? ChapterTitleArtImage)?.plan)
        var night = settings
        night.textColor = .white
        night.backgroundColor = .black
        engine.updateRenderSettings(night)
        engine.applyThemeChange(textColor: .white, backgroundColor: .black)
        await engine.refreshAppearanceRelayoutIfNeeded()
        let dark = try #require((try art(engine).image as? ChapterTitleArtImage)?.plan)
        #expect(dark != day, "drawn again with the design's dark style")

        let (verticalAdapter, verticalSettings) = designed { $0.writingMode = .verticalRTL }
        let vertical = await makeEngine(verticalAdapter, settings: verticalSettings)
        defer { vertical.cancelPendingWork() }
        let turned = try art(vertical)
        #expect(abs(turned.documentRect.rawValue.width - 112) < 0.5, "the design's height across the column: \(turned.documentRect)")
        #expect(turned.documentRect.rawValue.height > 112, "\(turned.documentRect)")
    }

    @Test("進階樣式 template in vertical text: its lines are columns, right to left")
    func titleTemplateVertical() async throws {
        var settings = Self.settings()
        settings.writingMode = .verticalRTL
        settings.chapterTitleStyle.advancedCSSEnabled = true
        settings.chapterTitleStyle = settings.chapterTitleStyle.sanitized()
        let chapters = StubOnlineChapters(["第1章 出發": Self.cached("<p>正文。</p>", title: "第1章 出發")])
        let adapter = OnlineBrowserLayoutResourceAdapter(provider: chapters, rules: { _ in [] })
        let engine = await makeEngine(adapter, settings: settings)
        defer { engine.cancelPendingWork() }
        let layout = try #require(engine.testLayout(for: 0))
        func text(_ string: String) throws -> TextFragment {
            let range = (layout.sourceText as NSString).range(of: string)
            return try #require(BrowserLayoutTestSupport.allTextFragments(layout.pages)
                .first { NSIntersectionRange($0.sourceRange, range).length > 0 })
        }
        let number = try text("第1章"), name = try text("出發"), body = try text("正文")
        #expect(number.documentRect.rawValue.midX > name.documentRect.rawValue.midX, "number, then name, leftwards")
        #expect(name.documentRect.rawValue.midX > body.documentRect.rawValue.midX)
    }

    @Test("進階樣式 design that does not draw leaves the title plain")
    func titleDesignThatDoesNotDraw() async throws {
        var settings = Self.settings()
        settings.chapterTitleStyle.advancedCSSEnabled = true
        var design = ChapterTitleDesign.default
        design.version = ChapterTitleDesign.currentVersion + 1
        settings.chapterTitleStyle.design = design
        let chapters = StubOnlineChapters(["第1章 出發": Self.cached("<p>正文。</p>", title: "第1章 出發")])
        let adapter = OnlineBrowserLayoutResourceAdapter(provider: chapters, rules: { _ in [] })
        let engine = await makeEngine(adapter, settings: settings)
        defer { engine.cancelPendingWork() }
        let layout = try #require(engine.testLayout(for: 0))
        #expect(!BrowserLayoutTestSupport.allImageFragments(layout.pages)
            .contains { $0.source == BrowserAddedPicture.chapterTitleName })
        let range = (layout.sourceText as NSString).range(of: "出發")
        let title = try #require(BrowserLayoutTestSupport.allTextFragments(layout.pages)
            .first { NSIntersectionRange($0.sourceRange, range).length > 0 })
        #expect(abs(title.font.pointSize - settings.chapterTitleStyle.size) < 0.5)
    }

    @Test("進階樣式 template: a theme change lays the title out again in the template's dark version")
    func titleTemplateFollowsTheTheme() async throws {
        var settings = Self.settings()
        settings.chapterTitleStyle.advancedCSSEnabled = true
        settings.chapterTitleStyle = settings.chapterTitleStyle.sanitized()
        let chapters = StubOnlineChapters(["第1章 出發": Self.cached("<p>正文。</p>", title: "第1章 出發")])
        let adapter = OnlineBrowserLayoutResourceAdapter(provider: chapters, rules: { _ in [] })
        let engine = await makeEngine(adapter, settings: settings)
        defer { engine.cancelPendingWork() }
        func nameColor() throws -> [Int]? {
            let layout = try #require(engine.testLayout(for: 0))
            let range = (layout.sourceText as NSString).range(of: "出發")
            let name = try #require(BrowserLayoutTestSupport.allTextFragments(layout.pages)
                .first { NSIntersectionRange($0.sourceRange, range).length > 0 })
            return name.color.cgColor.components?.prefix(3).map { Int(($0 * 255).rounded()) }
        }
        #expect(adapter.drawsInThemeColors(forChapter: 0))
        #expect(try nameColor() == [0x1C, 0x1C, 0x1E])

        var night = settings
        night.textColor = .white
        night.backgroundColor = .black
        engine.updateRenderSettings(night)
        engine.applyThemeChange(textColor: .white, backgroundColor: .black)
        await engine.refreshAppearanceRelayoutIfNeeded()
        #expect(try nameColor() == [0xF2, 0xF2, 0xF7], "the dark template")
    }

    @Test("a 段評 is drawn at the reading size, and drawn again in a new theme's colours")
    func reviewBubbleFollowsTheTheme() async throws {
        let chapters = StubOnlineChapters([
            "第1章 出發": Self.cached("<p>有段評的一段。\(Self.review(12))</p>", title: "第1章 出發"),
            "第2章 回來": Self.cached("<p>沒有段評。</p>", title: "第2章 回來"),
        ])
        let adapter = OnlineBrowserLayoutResourceAdapter(provider: chapters, rules: { _ in [] })
        let engine = await makeEngine(adapter)
        defer { engine.cancelPendingWork() }
        #expect(await engine.preloadChapter(at: 1).isReady)

        let layout = try #require(engine.testLayout(for: 0))
        let bubble = try #require(BrowserLayoutTestSupport.allImageFragments(layout.pages)
            .first { $0.source.hasPrefix(BrowserAddedPicture.scheme + ":") })
        #expect(bubble.isAddedContent && bubble.linkTarget?.hasPrefix("ydreview://") == true)
        let drawn = try #require(await adapter.loadImage(forChapter: 0, source: bubble.source, renderWidth: 276))
        #expect(drawn.size.height > 8 && drawn.size.height < 40, "about a line of 17 pt: \(drawn.size)")
        #expect(adapter.drawsInThemeColors(forChapter: 0) && !adapter.drawsInThemeColors(forChapter: 1))
        #expect(BrowserChapterAdditions(base: adapter, source: nil).drawsInThemeColors(forChapter: 0))

        var night = Self.settings()
        night.textColor = .white
        night.backgroundColor = .black
        engine.updateRenderSettings(night)
        engine.applyThemeChange(textColor: .white, backgroundColor: .black)
        await engine.refreshAppearanceRelayoutIfNeeded()
        #expect(engine.testLayout(for: 0)?.themeTextColor == .white, "the bubble's chapter is laid out again")
    }

    @Test("a chapter with no picture in the theme's colours keeps its layout through a theme change")
    func themeChangeLeavesPlainChapters() async throws {
        let chapters = StubOnlineChapters(["第1章 出發": Self.cached("<p>沒有段評。</p>", title: "第1章 出發")])
        let adapter = OnlineBrowserLayoutResourceAdapter(provider: chapters, rules: { _ in [] })
        let engine = await makeEngine(adapter)
        defer { engine.cancelPendingWork() }

        engine.applyThemeChange(textColor: .white, backgroundColor: .black)
        await engine.refreshAppearanceRelayoutIfNeeded()
        #expect(engine.testLayout(for: 0)?.themeTextColor == .black)
    }

    // MARK: - Media

    @Test("media go out with the source's headers; a page with its chapter as Referer")
    func mediaRequests() async throws {
        let chapters = StubOnlineChapters(["第1章": Self.cached("<p>影片。</p>", title: "第1章")], sourceHref: Self.chapterURL)
        let adapter = OnlineBrowserLayoutResourceAdapter(
            provider: chapters, imageHeaders: ["User-Agent": "source-ua", "Referer": "https://source.invalid/"],
            rules: { _ in [] })
        _ = try await adapter.chapterHTML(at: 0)
        func resolved(_ kind: EPUBMediaKind, _ src: String, poster: String? = nil) -> EPUBMediaAttachment {
            adapter.resolveMediaAttachment(forChapter: 0, media: EPUBMediaAttachment(
                kind: kind, sourceHref: src, mediaType: nil, title: nil, posterHref: poster))
        }

        let video = resolved(.video, "https://cdn.invalid/egg.mp4", poster: "egg.jpg")
        #expect(OnlineImageRequestOptions.decode(video.sourceHref).src == "https://cdn.invalid/egg.mp4")
        #expect(OnlineImageRequestOptions.decode(video.sourceHref).headers
            == ["User-Agent": "source-ua", "Referer": "https://source.invalid/"])
        #expect(OnlineImageRequestOptions.decode(video.posterHref ?? "").src == "https://\(Self.host)/book/7/egg.jpg")

        let own = resolved(.video, OnlineImageRequestOptions.encoding(
            src: "https://cdn.invalid/egg.mp4", headers: ["Referer": "https://own.invalid/"]))
        #expect(OnlineImageRequestOptions.decode(own.sourceHref).headers["Referer"] == "https://own.invalid/")

        let page = resolved(.webPage, "https://player.invalid/embed/3")
        #expect(OnlineImageRequestOptions.decode(page.sourceHref).headers == ["Referer": Self.chapterURL])
        let embed = ReaderWebEmbed(src: page.sourceHref, title: nil, referer: nil)
        #expect(embed.host == "player.invalid")
    }
}

// MARK: - Fixtures

/// A 來源配置's cached chapters: a nil body is a chapter not downloaded.
private final class StubOnlineChapters: BookContentProvider, @unchecked Sendable {
    private struct State {
        var bodies: [Int: String]
        var reads: [Int: Int] = [:]
    }

    private let titles: [String]
    private let sourceHref: String?
    private let lock = NSLock()
    private var state: State

    init(_ chapters: KeyValuePairs<String, String?>, sourceHref: String? = nil) {
        titles = chapters.map(\.key)
        var bodies: [Int: String] = [:]
        for (index, chapter) in chapters.enumerated() { bodies[index] = chapter.value }
        state = State(bodies: bodies)
        self.sourceHref = sourceHref
    }

    var totalChapters: Int { titles.count }
    func chapterTitle(at index: Int) -> String { titles[index] }
    func reads(_ index: Int) -> Int { lock.withLock { state.reads[index, default: 0] } }
    func set(_ index: Int, _ body: String) { lock.withLock { state.bodies[index] = body } }

    func contentForChapter(index: Int) async throws -> ChapterContentPayload {
        let body: String? = lock.withLock {
            state.reads[index, default: 0] += 1
            return state.bodies[index]
        }
        guard let body else { throw BookContentProviderError.contentNotCached(index) }
        return ChapterContentPayload(index: index, title: titles[index], plainText: "", body: .html(body),
                                     sourceHref: sourceHref)
    }
}

/// The replace rules a test sets.
private final class RuleBox: @unchecked Sendable {
    private let lock = NSLock()
    private var rules: [ReplaceRule] = []
    var value: [ReplaceRule] {
        get { lock.withLock { rules } }
        set { lock.withLock { rules = newValue } }
    }
}

/// Answers every request to the test host with `body`, and records what was asked.
private final class AdapterImageURLProtocol: URLProtocol {
    struct Request: Equatable {
        let url: String
        let userAgent: String?
        let referer: String?
    }

    /// `URLProtocol.registerClass` reaches only `URLSession.shared`, which the app does not use.
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AdapterImageURLProtocol.self]
        return URLSession(configuration: configuration)
    }()

    private static let lock = NSLock()
    nonisolated(unsafe) private static var recorded: [Request] = []
    nonisolated(unsafe) private static var payload = Data()

    static var requests: [Request] { lock.withLock { recorded } }

    static func reset(body: Data) {
        lock.withLock {
            recorded = []
            payload = body
        }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "plates-adapter.invalid"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body: Data = Self.lock.withLock {
            Self.recorded.append(Request(
                url: request.url?.absoluteString ?? "",
                userAgent: request.value(forHTTPHeaderField: "User-Agent"),
                referer: request.value(forHTTPHeaderField: "Referer")
            ))
            return Self.payload
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "image/png"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
