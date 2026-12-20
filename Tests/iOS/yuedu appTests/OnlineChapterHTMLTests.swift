@testable import YueduCoreText
import Testing
import SwiftSoup
import UIKit
@testable import yuedu_app

/// An online chapter's cached HTML made ready for the browser engine (`OnlineChapterHTML`): the
/// text a position counts in, frozen here as the legacy builder showed it (PLAN 3-0), without
/// calling that builder, which phase 5 deletes.
@MainActor
@Suite("Online chapter HTML for the browser engine")
struct OnlineChapterHTMLTests {
    private static let title = "第1章 出發"

    /// The chapter as `ChapterFetcher` caches it.
    private static func cached(_ content: String, title: String = Self.title) -> ChapterRenderBody {
        .html("""
        <!DOCTYPE html>
        <html lang="zh-Hant"><head><meta charset="utf-8" /><title>\(title)</title></head>
        <body><article id="reader-content">
        <h1>\(title)</h1>
        \(content)
        </article></body></html>
        """)
    }

    private func rule(_ pattern: String, _ replacement: String, regex: Bool = true) -> ReplaceRule {
        ReplaceRule(name: "test", pattern: pattern, replacement: replacement, isRegex: regex, sortOrder: 100)
    }

    /// The text the package reads from `body` once it is prepared.
    private func text(_ body: ChapterRenderBody, title: String = Self.title, conversion: TextConversion = .original,
                      rules: [ReplaceRule] = []) async throws -> String {
        let html = try OnlineChapterHTML.prepared(body, title: title, conversion: conversion, rules: rules).html
        return try await BrowserLayoutTestSupport.layout(html, width: 300, height: 400).doc.lastSourceText
    }

    @Test("the title is the chapter's, once, and the source's copy of it gives way")
    func titleOnce() async throws {
        #expect(try await text(Self.cached("<p>正文。</p>")) == "第1章 出發正文。")
        // The source's title spelled with other spaces is still its copy.
        #expect(try await text(Self.cached("<p>正文。</p>", title: "第1章  出發")) == "第1章 出發正文。")
        // A source with no copy of it gets the title before its text.
        #expect(try await text(.html("<div><p>正文。</p></div>")) == "第1章 出發正文。")
        // A plain-text chapter, its first line the title.
        #expect(try await text(.plainText("第1章 出發\n　　正文。\n第二段。")) == "第1章 出發正文。第二段。")
        // No title, no heading.
        #expect(try await text(.plainText("正文。"), title: " ") == "正文。")
    }

    @Test("the title is the reader's heading, carrying the pictures of the source's copy")
    func titleKeepsItsPictures() throws {
        let html = try OnlineChapterHTML.prepared(
            Self.cached(#"<p>正文。</p>"#, title: #"第1章 出發<a href="ydreview://r?d=t" class="yd-review">7</a>"#),
            title: Self.title, conversion: .original, rules: []).html
        #expect(html.contains(#"<h1 class="yd-chapter-title"><span class="yd-title-number">第1章</span><span class="yd-title-separator"> </span><span class="yd-title-name">出發</span><a href="ydreview://r?d=t" class="yd-review">7</a></h1>"#),
                "\(html)")
        // A title with no number is one line of text.
        let plain = try OnlineChapterHTML.prepared(.plainText("正文。"), title: "楔子", conversion: .original, rules: []).html
        #expect(plain.contains(#"<h1 class="yd-chapter-title">楔子</h1>"#), "\(plain)")
        #expect(html.components(separatedBy: "<h1").count == 2, "one heading: \(html)")
    }

    @Test("the whitespace a paragraph or a forced line starts with goes; inside a line it stays")
    func leadingWhitespace() async throws {
        #expect(try await text(Self.cached("<p>　　第一段。</p><p>&nbsp; “對話。”他說。</p><p><span>　 第三</span>段</p>"))
                == "第1章 出發第一段。“對話。”他說。第三段")
        #expect(try await text(Self.cached("<div>　　第一行<br>　　第二行<br><br>　　第三行　有空格</div>"))
                == "第1章 出發第一行\n第二行\n\n第三行　有空格")
        #expect(try await text(Self.cached("<pre>  原樣\n  保留</pre>")) == "第1章 出發  原樣\n  保留")
    }

    @Test("繁簡 reads each run of text whole, across its inline elements")
    func conversion() async throws {
        #expect(try await text(Self.cached("<p>复<b>制</b>一段文字。</p>"), conversion: .toTraditional)
                == "第1章 出發複製一段文字。")
        #expect(try await text(Self.cached("<p>這裡沒有要轉的</p>"), title: "第1章 出發", conversion: .toSimplified)
                == "第1章 出发这里没有要转的")
    }

    @Test("a rule reads the chapter's text across inline elements and writes each edit back into it")
    func rules() async throws {
        // Across an inline element: the replacement goes into the first node.
        #expect(try await text(Self.cached("<p>甲<b>乙</b>丙。</p><p>次段。</p>"), rules: [rule("甲乙", "X", regex: false)])
                == "第1章 出發X丙。次段。")
        // ^ and $ are each paragraph's ends.
        #expect(try await text(Self.cached("<p>廣告：某站</p><p>正文。</p>"), rules: [rule("^廣告.*$", "")])
                == "第1章 出發正文。")
        // A match across two paragraphs deletes from both and joins nothing.
        #expect(try await text(Self.cached("<p>第一段結尾</p><p>第二段開頭</p>"), rules: [rule("結尾\\n第二", "接")])
                == "第1章 出發第一段接段開頭")
        // The title is never a rule's.
        #expect(try await text(Self.cached("<p>第1章的回憶。</p>"), rules: [rule("第1章", "X", regex: false)])
                == "第1章 出發X的回憶。")
        // Each rule reads what the ones before it left; `$1` is the group.
        #expect(try await text(Self.cached("<p>永夜與長夜</p>"),
                               rules: [rule("永夜", "長夜", regex: false), rule("(長)夜", "$1日")])
                == "第1章 出發長日與長日")
        // After 繁簡: a rule written for the converted text matches it.
        #expect(try await text(Self.cached("<p>复制</p>"), conversion: .toTraditional, rules: [rule("複製", "抄", regex: false)])
                == "第1章 出發抄")
    }

    @Test("a rule that covers a 段評 whole removes it with the text, and leaves one it does not")
    func rulesAndReviews() throws {
        let review = #"<a href="ydreview://r?d=a" class="yd-review">3</a>"#
        let deleted = try OnlineChapterHTML.prepared(Self.cached("<p>廣告文字\(review)</p><p>正文。</p>"), title: Self.title,
                                                     conversion: .original, rules: [rule("^.*廣告.*$", "")]).html
        #expect(!deleted.contains("ydreview://r?d=a"), "\(deleted)")
        let kept = try OnlineChapterHTML.prepared(Self.cached("<p>一段文字\(review)</p>"), title: Self.title,
                                                  conversion: .original, rules: [rule("文字", "話", regex: false)]).html
        #expect(kept.contains("一段話<a href=\"ydreview://r?d=a\""), "\(kept)")
        // `$` sees the 段評 as a character after the text, as the legacy string held one there.
        let anchored = try OnlineChapterHTML.prepared(Self.cached("<p>結尾空白  \(review)</p>"), title: Self.title,
                                                      conversion: .original, rules: [rule("\\s+$", "")]).html
        #expect(anchored.contains("結尾空白  <a"), "\(anchored)")
        // A source's 段評 picture is a character to the rules too.
        let picture = #"<a href="ydreview://r?d=p" class="yd-review-image"><img data-yd-imgstyle="text" src="data:image/png;base64,AA"></a>"#
        let gone = try OnlineChapterHTML.prepared(Self.cached("<p>廣告文字\(picture)</p><p>正文。</p>"), title: Self.title,
                                                  conversion: .original, rules: [rule("^.*廣告.*$", "")])
        #expect(!gone.html.contains("ydreview://r?d=p") && gone.pictures.isEmpty, "\(gone.html)")
        let stays = try OnlineChapterHTML.prepared(Self.cached("<p>結尾空白  \(picture)</p>"), title: Self.title,
                                                   conversion: .original, rules: [rule("\\s+$", "")])
        #expect(stays.html.contains("結尾空白  <a") && !stays.html.contains("\u{FFFC}"), "\(stays.html)")
    }

    /// A count marker as the fetcher writes one (`ReaderHTMLUtilities.rewriteReviewComments`).
    private static func review(_ count: Int) -> String {
        ReaderHTMLUtilities.rewriteReviewComments(
            #"<comment count="\#(count)" onClick="java.startBrowser('https://example.com/r?p=\#(count)','段评')"/>"#)
    }

    @Test("a 段評 is an added picture: the chapter's text is the same with the reviews and without")
    func reviewsTakeNoCharacter() async throws {
        let with = Self.cached("<p>　　第一段。\(Self.review(3))</p><p>“第二段。”\(Self.review(12))</p><p>\(Self.review(1))</p><p>第四段。</p>",
                               title: "第1章 出發\(Self.review(7))")
        let without = Self.cached("<p>　　第一段。</p><p>“第二段。”</p><p></p><p>第四段。</p>")
        #expect(try await text(with) == text(without))
        #expect(try await text(with) == "第1章 出發第一段。“第二段。”第四段。")

        let prepared = try OnlineChapterHTML.prepared(with, title: Self.title, conversion: .original, rules: [])
        #expect(prepared.pictures == [
            "yd-added:bubble/3/--": .bubble(count: "3", traits: .plain),
            "yd-added:bubble/12/--": .bubble(count: "12", traits: .plain),
            "yd-added:bubble/1/--": .bubble(count: "1", traits: .plain),
            "yd-added:bubble/7/--": .bubble(count: "7", traits: .plain),
        ])
        let body = try #require(prepared.html.components(separatedBy: "<body>").last)
        #expect(!body.contains("yd-review"), "no count is drawn as text: \(body)")
        let laid = try await BrowserLayoutTestSupport.layout(prepared.html, width: 300, height: 400, imageLoader: { _ in
            BrowserLayoutTestSupport.makeImage(size: CGSize(width: 17, height: 17), color: .gray)
        })
        let bubbles = BrowserLayoutTestSupport.allImageFragments(laid.pages).filter(\.isAddedContent)
        #expect(bubbles.count == 4)
        #expect(bubbles.allSatisfy { $0.linkTarget?.hasPrefix("ydreview://") == true }, "each opens its reviews")
    }

    @Test("a source's 段評 pictures are added: a bubble at the text's size, a card on its own line")
    func reviewPictures() async throws {
        let bubble = #"<a href="ydreview://r?d=b" class="yd-review-image"><img data-yd-imgstyle="TEXT" src="data:image/png;base64,BB"></a>"#
        let card = #"<a href="ydreview://r?d=c" class="yd-review-image" data-yd-review-style="full"><img src="data:image/png;base64,CC"></a>"#
        let own = #"<img data-yd-imgstyle="text" src="data:image/png;base64,DD">"#
        let with = Self.cached("<p>一段。\(bubble)</p>\(card)<p>表情\(own)。</p>")
        let prepared = try OnlineChapterHTML.prepared(with, title: Self.title, conversion: .original, rules: [],
                                                      bubbleWidthEm: 1.2)
        // Neither is a bubble the reader recognises: drawn as they are, a character wide.
        let wide = BrowserAddedPicture.sourceBubbleName(source: "data:image/png;base64,BB", widthEm: 1.5556)
        let narrow = BrowserAddedPicture.sourceBubbleName(source: "data:image/png;base64,DD", widthEm: 1)
        #expect(prepared.pictures == [wide: .sourceBubble(source: "data:image/png;base64,BB", widthEm: 1.5556),
                                      narrow: .sourceBubble(source: "data:image/png;base64,DD", widthEm: 1)])
        #expect(wide != BrowserAddedPicture.sourceBubbleName(source: "data:image/png;base64,BB", widthEm: 1))

        let picture = BrowserLayoutTestSupport.makeImage(size: CGSize(width: 40, height: 40), color: .gray)
        let laid = try await BrowserLayoutTestSupport.layout(prepared.html, width: 300, height: 400,
                                                             imageLoader: { _ in picture })
        let images = BrowserLayoutTestSupport.allImageFragments(laid.pages)
        let added = images.filter(\.isAddedContent)
        #expect(added.count == 2, "the bubble and the card: \(images.map(\.source))")
        #expect(added.allSatisfy { $0.linkTarget?.hasPrefix("ydreview://") == true })
        let drawnBubble = try #require(added.first { $0.source == wide })
        #expect(abs(drawnBubble.rect.rawValue.width - 17 * 1.5556) < 0.6, "\(drawnBubble.rect.rawValue)")
        let drawnCard = try #require(added.first { $0.source == "data:image/png;base64,CC" })
        #expect(abs(drawnCard.rect.rawValue.midX - 150) < 1, "the card is centred: \(drawnCard.rect.rawValue)")
        let drawnOwn = try #require(images.first { $0.source == narrow })
        #expect(!drawnOwn.isAddedContent && abs(drawnOwn.rect.rawValue.width - 17) < 0.6)
        // The 段評 take no character; the chapter's own picture keeps one.
        let without = Self.cached("<p>一段。</p><p>表情\(own)。</p>")
        #expect(try await text(with) == text(without))
    }
}

/// An online chapter laid out by the engine as the reader would: the text stage, then the
/// reader's title sheet and defaults (`ReaderStyleSheet`, `readerChapters`).
@MainActor
struct OnlineChapterEngineTests {
    private static let renderSize = CGSize(width: 300, height: 400)

    private func layout(_ body: String, title: String = "第1章 出發", rules: [ReplaceRule] = [], css: [String] = [],
                        paragraphSpacing: CGFloat = 6,
                        _ configure: (inout ReaderRenderSettings) -> Void = { _ in }) async throws -> BrowserChapterLayout {
        var settings = ReaderRenderSettings(
            theme: "paper", textColor: .black, backgroundColor: .white,
            fontSize: 17, lineHeightMultiple: 1.4, lineSpacing: 0, paragraphSpacing: paragraphSpacing,
            letterSpacing: 0, marginH: 12, marginV: 12, footerHeight: 24,
            contentInsets: UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        )
        settings.firstLineIndentEm = 2
        configure(&settings)
        let cached = #"<article id="reader-content">\#(body)</article>"#
        let html = try OnlineChapterHTML.prepared(.html(cached), title: title, conversion: settings.textConversion,
                                                  rules: rules, titleArt: ChapterTitleArt.resolve(settings)).html
        let resource = MockBrowserLayoutResource(chapters: [.init(title: title, href: "c.xhtml", html: html, css: css)])
        resource.preparesChapterText = true
        let store = CharOffsetStore(directoryURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("online-\(UUID().uuidString)"))
        let delegate = CoreTextPageEngine(attributedBuilder: MockAttributedStringBuilder(texts: [title]),
                                          renderSettings: settings, offsetStore: store)
        let engine = BrowserLayoutPageEngine(resource: resource, delegate: delegate, settings: settings, mode: .browserAuto)
        await engine.start(renderSize: Self.renderSize, bookId: "online")
        return try #require(engine.testLayout(for: 0))
    }

    private static func fragment(_ text: String, in layout: BrowserChapterLayout) throws -> TextFragment {
        let range = (layout.sourceText as NSString).range(of: text)
        return try #require(BrowserLayoutTestSupport.allTextFragments(layout.pages)
            .first { NSIntersectionRange($0.sourceRange, range).length > 0 }, "\(text) in \(layout.sourceText)")
    }

    private static func rule(_ pattern: String, _ replacement: String) -> ReplaceRule {
        ReplaceRule(name: "test", pattern: pattern, replacement: replacement, isRegex: false, sortOrder: 100)
    }

    @Test("the title is the reader's, whatever 套用書本間距 says")
    func titleFollowsTheReader() async throws {
        for usesBookSpacing in [true, false] {
            let layout = try await layout("<p>正文。</p>") {
                $0.usesBookSpacing = usesBookSpacing
                $0.chapterTitleStyle.size = 26
                $0.chapterTitleStyle.topSpacing = 30
            }
            let title = try Self.fragment("出發", in: layout)
            #expect(abs(title.font.pointSize - 26) < 0.5)
            #expect(abs(title.documentRect.minY - 30) < 1, "上距 from the top: \(title.documentRect)")
        }
        let hidden = try await layout("<p>正文。</p>") { $0.chapterTitleStyle.visible = false }
        #expect(hidden.sourceText == "正文。")
    }

    @Test("下距 is the gap under the title, whatever 段距 is; 下距 moves it as set")
    func titleSpacing() async throws {
        func gap(_ spacing: CGFloat, bottom: CGFloat) async throws -> CGFloat {
            let layout = try await layout("<p>正文。</p>", paragraphSpacing: spacing) {
                $0.chapterTitleStyle.bottomSpacing = bottom
            }
            return try Self.fragment("正文", in: layout).baselineY - Self.fragment("出發", in: layout).baselineY
        }
        let plain = try await gap(0, bottom: 10)
        #expect(abs(try await gap(20, bottom: 10) - plain) < 0.5, "段距 does not reach the title's gap")
        #expect(abs(try await gap(0, bottom: 60) - plain - 50) < 0.5)
    }

    @Test("拆分標題: the number on its own line at 數字大小, the space between them gone")
    func splitTitle() async throws {
        func split(_ spacing: CGFloat) async throws -> BrowserChapterLayout {
            try await self.layout("<p>正文。</p>", title: "第1章　出發", paragraphSpacing: spacing) {
                $0.chapterTitleStyle.size = 30
                $0.chapterTitleStyle.alignment = .left
                $0.chapterTitleStyle.splitEnabled = true
                $0.chapterTitleStyle.numberRelativeSize = 0.6
            }
        }
        let layout = try await split(0)
        #expect(layout.sourceText.hasPrefix("第1章出發"), "\(layout.sourceText)")
        let number = try Self.fragment("第1章", in: layout)
        let name = try Self.fragment("出發", in: layout)
        #expect(abs(number.font.pointSize - 18) < 0.5)
        #expect(abs(name.font.pointSize - 30) < 0.5)
        #expect(abs(name.documentRect.minX - number.documentRect.minX) < 0.5, "the name starts its line")
        #expect(name.documentRect.minY - number.documentRect.maxY > -0.5, "two lines")
        let spaced = try await split(20)
        let numberToName = name.baselineY - number.baselineY
        #expect(abs((try Self.fragment("出發", in: spaced).baselineY - Self.fragment("第1章", in: spaced).baselineY)
            - numberToName) < 0.5, "段距 does not reach the gap inside the title")
        // Without 拆分標題 the title is one line, its text as written.
        let whole = try await self.layout("<p>正文。</p>", title: "第1章　出發")
        #expect(whole.sourceText.hasPrefix("第1章　出發"))
    }

    /// 進階樣式 switched on with no design made: the default template (簡約置中), as the
    /// built-in presets are templates too.
    private static func templated(_ settings: inout ReaderRenderSettings, size: CGFloat = 30, bottom: CGFloat = 24) {
        settings.chapterTitleStyle.advancedCSSEnabled = true
        settings.chapterTitleStyle.size = size
        settings.chapterTitleStyle.bottomSpacing = bottom
        settings.chapterTitleStyle = settings.chapterTitleStyle.sanitized()
    }

    @Test("進階樣式 template: the template is the title, its 1em 大小, in the page's light or dark version")
    func titleTemplate() async throws {
        let layout = try await layout("<p>正文。</p>", title: "第1章 出發") { Self.templated(&$0) }
        #expect(layout.sourceText.hasPrefix("第1章出發正文"), "\(layout.sourceText)")
        let number = try Self.fragment("第1章", in: layout)
        let name = try Self.fragment("出發", in: layout)
        #expect(abs(number.font.pointSize - 16.5) < 0.5, "0.55em of 30")
        #expect(abs(name.font.pointSize - 30) < 0.5)
        #expect(name.font.fontDescriptor.symbolicTraits.contains(.traitBold))
        #expect(abs(name.documentRect.rawValue.midX - 138) < 1, "centred in the 276pt column: \(name.documentRect)")
        #expect(name.color.cgColor.components?.prefix(3).map { Int(($0 * 255).rounded()) } == [0x1C, 0x1C, 0x1E])
        let night = try await self.layout("<p>正文。</p>", title: "第1章 出發") {
            Self.templated(&$0)
            $0.backgroundColor = .black
            $0.textColor = .white
        }
        #expect(try Self.fragment("出發", in: night).color.cgColor.components?.prefix(3)
            .map { Int(($0 * 255).rounded()) } == [0xF2, 0xF2, 0xF7], "the dark template on a dark page")
        // A template the title editor does not read leaves the title plain.
        let unread = try await self.layout("<p>正文。</p>", title: "第1章 出發") {
            Self.templated(&$0)
            $0.chapterTitleStyle.design?.legacySource = .init(light: "<b>{name}</b>", dark: "<b>{name}</b>")
        }
        #expect(unread.sourceText.hasPrefix("第1章 出發"))
        #expect(abs(try Self.fragment("出發", in: unread).font.pointSize - 30) < 0.5)
    }

    @Test("進階樣式 template: 上距 and 下距 around it, 段距 neither inside it nor under it")
    func titleTemplateSpacing() async throws {
        func templated(_ spacing: CGFloat, bottom: CGFloat) async throws -> BrowserChapterLayout {
            try await layout("<p>正文。</p>", title: "第1章 出發", paragraphSpacing: spacing) {
                Self.templated(&$0, bottom: bottom)
                $0.chapterTitleStyle.topSpacing = 30
            }
        }
        func gaps(_ layout: BrowserChapterLayout) throws -> (inside: CGFloat, under: CGFloat) {
            let number = try Self.fragment("第1章", in: layout)
            let name = try Self.fragment("出發", in: layout)
            return (name.baselineY - number.baselineY, try Self.fragment("正文", in: layout).baselineY - name.baselineY)
        }
        let plain = try await templated(0, bottom: 10)
        #expect(try Self.fragment("第1章", in: plain).documentRect.minY > 30 - 0.5, "上距 above the template")
        let spaced = try await templated(20, bottom: 10)
        #expect(abs(try gaps(spaced).inside - gaps(plain).inside) < 0.5, "段距 does not reach inside the template")
        #expect(abs(try gaps(spaced).under - gaps(plain).under) < 0.5, "段距 does not reach the gap under it")
        #expect(abs(try gaps(try await templated(0, bottom: 60)).under - gaps(plain).under - 50) < 0.5)
    }

    @Test("字重 of the title sets the title, not the body")
    func titleWeight() async throws {
        let layout = try await layout("<p>正文。</p>") {
            $0.chapterTitleStyle.weight = .bold
            $0.bodyFontWeight = 300
        }
        #expect(try Self.fragment("出發", in: layout).font.fontDescriptor.symbolicTraits.contains(.traitBold))
        #expect(try !Self.fragment("正文", in: layout).font.fontDescriptor.symbolicTraits.contains(.traitBold))
    }

    @Test("段首縮排 indents each paragraph unless the source says otherwise; only 段距 is between paragraphs")
    func paragraphs() async throws {
        let layout = try await layout("<p>第一段。</p><p>第二段。</p>", paragraphSpacing: 10)
        let first = try Self.fragment("第一段", in: layout)
        let second = try Self.fragment("第二段", in: layout)
        #expect(abs(first.documentRect.minX - 34) < 0.5, "2em at 17pt from the column's edge: \(first.documentRect)")
        #expect(abs(second.documentRect.minX - 34) < 0.5)
        let advance = second.baselineY - first.baselineY
        let tight = try await self.layout("<p>第一段。</p><p>第二段。</p>", paragraphSpacing: 0)
        let tightAdvance = try Self.fragment("第二段", in: tight).baselineY - Self.fragment("第一段", in: tight).baselineY
        #expect(abs(advance - tightAdvance - 10) < 0.5, "段距 separates them")
        #expect(tightAdvance < 17 * 1.4 + 1, "and nothing else: \(tightAdvance)")
        let unindented = try await self.layout("<p>第一段。</p>", css: ["p { text-indent: 0 }"])
        #expect(abs(try Self.fragment("第一段", in: unindented).documentRect.minX) < 0.5, "the source's own wins")
    }

    @Test("進階樣式 in the text stage: a template is the title, filled in; a design starts the heading with its picture")
    func titleArtInTheText() throws {
        let body = ChapterRenderBody.html(#"<article id="reader-content"><p>出發了。</p></article>"#)
        let template = try OnlineChapterHTML.prepared(
            body, title: "第1章 出發", conversion: .original,
            rules: [ReplaceRule(name: "t", pattern: "出發", replacement: "回來", isRegex: false, sortOrder: 1)],
            titleArt: .template(#"<div style="color:#111">{number}</div><div>— {name} —</div>"#))
        let document = try SwiftSoup.parse(template.html)
        let title = try #require(try document.select("div.\(ReaderChapterTitleStyleSheet.templateClass)").first())
        #expect(try title.child(0).children().map { try $0.text() } == ["第1章", "— 出發 —"],
                "filled in, and the rules leave it")
        #expect(try document.select("h1").isEmpty())
        #expect(try document.select("p").text() == "回來了。")
        #expect(template.pictures.isEmpty)

        let escaped = try OnlineChapterHTML.prepared(body, title: "第1章 <b>&", conversion: .original, rules: [],
                                                     titleArt: .template("<div>{name}</div>"))
        #expect(try SwiftSoup.parse(escaped.html).select("div.\(ReaderChapterTitleStyleSheet.templateClass) b").isEmpty())

        let design = try OnlineChapterHTML.prepared(body, title: "第1章 出發", conversion: .original, rules: [],
                                                    titleArt: .design)
        let heading = try #require(try SwiftSoup.parse(design.html).select("h1").first())
        #expect(heading.hasClass(ReaderChapterTitleStyleSheet.designedClass))
        let picture = try #require(heading.children().first())
        #expect(picture.tagName() == "img" && picture.hasAttr(BrowserAddedContent.attributeName))
        #expect(try picture.attr("src") == BrowserAddedPicture.chapterTitleName)
        #expect(try heading.text() == "第1章 出發", "the title's text stays the chapter's")
        #expect(design.pictures == [BrowserAddedPicture.chapterTitleName: .chapterTitle("第1章 出發")])
    }

    @Test("a picture alone in its block marks the block; one in a line of text, a 段評 or a list item does not")
    func standalonePictures() throws {
        let marked = OnlineChapterHTML.standalonePictureClass
        func classes(_ content: String) throws -> [String: Bool] {
            let cached = #"<html><body><article id="reader-content">\#(content)</article></body></html>"#
            let html = try OnlineChapterHTML.prepared(.html(cached), title: "第1章 出發", conversion: .original,
                                                      rules: []).html
            let document = try SwiftSoup.parse(html)
            var result: [String: Bool] = [:]
            for element in try document.select("[id]").array() {
                let id = try element.attr("id")
                if id != "reader-content" { result[id] = element.hasClass(marked) }
            }
            return result
        }
        let found = try classes("""
            <p id="alone"><img src="a.png"></p>
            <p id="linked"> <a href="x.html"><span><img src="a.png"></span></a><br/></p>
            <p id="text">圖<img src="a.png"></p>
            <div id="outer"><p id="inner"><img src="a.png"></p></div>
            <ul><li id="item"><img src="a.png"></li></ul>
            <p id="vector"><svg width="10" height="10"></svg></p>
            <p id="textSized"><img data-yd-imgstyle="text" src="b.png"></p>
            """)
        #expect(found == ["alone": true, "linked": true, "text": false, "outer": false, "inner": true,
                          "item": false, "vector": true, "textSized": false])
        let bare = try OnlineChapterHTML.prepared(
            .html(#"<html><body><p>段。</p><img id="bare" src="a.png"><p>段。</p></body></html>"#),
            title: "", conversion: .original, rules: []).html
        #expect(try SwiftSoup.parse(bare).getElementById("bare")?.hasClass(marked) == true,
                "a picture standing in the body is marked itself")
    }

    @Test("the reader's defaults are the user sheet: a source's * rule wins over them")
    func defaultsLoseToTheSource() async throws {
        let layout = try await layout("<p>第一段。</p><p>第二段。</p>", css: ["* { margin-block-start: 20px }"],
                                      paragraphSpacing: 0)
        let tight = try await self.layout("<p>第一段。</p><p>第二段。</p>", paragraphSpacing: 0)
        let advance = try Self.fragment("第二段", in: layout).baselineY - Self.fragment("第一段", in: layout).baselineY
        let tightAdvance = try Self.fragment("第二段", in: tight).baselineY - Self.fragment("第一段", in: tight).baselineY
        #expect(abs(advance - tightAdvance - 20) < 0.5, "the source's margin, not the reader's 0: \(advance)")
    }

    @Test("繁簡 is written once: a rule after it stands")
    func conversionOnce() async throws {
        let layout = try await layout("<p>复制。</p>", rules: [Self.rule("複製", "复制")]) {
            $0.textConversion = .toTraditional
        }
        #expect(layout.sourceText.hasSuffix("复制。"), "\(layout.sourceText)")
    }
}
