@testable import YueduCoreText
import CoreText
import Foundation
import SwiftSoup
import Testing
import UIKit
@testable import yuedu_app

// MARK: - Online reader pipeline unification

@Suite("Online reader pipeline unification", .serialized)
@MainActor
struct OnlineReaderPipelineUnificationTests {

    // MARK: - Render body explicit typing

    @Test("render body makes HTML versus text explicit")
    func renderBodyIsExplicit() {
        let html = ChapterRenderBody.html("<p>正文</p>")
        let text = ChapterRenderBody.plainText("正文")

        #expect(html != text)
        #expect(text.byteCount == "正文".lengthOfBytes(using: .utf8))
    }

    // MARK: - Provider HTML paragraph boundaries

    @Test("single HTML paragraph wrapping source newlines becomes distinct <p> paragraphs")
    func singleHTMLParagraphWithInteriorNewlinesRendersDistinctParagraphs() async throws {
        let normalizedHTML = await ChapterFetcher.shared.buildRenderableNormalizedHTML(
            title: "第一章",
            plainTextContent: "第一段。\n第二段。\n第三段。\n第四段。",
            rawHTMLContent: "<p>第一段。\r\n　　第二段。\r\n　　第三段。\r\n　　第四段。</p>"
        )
        #expect(
            normalizedHTML.components(separatedBy: "<p>").count - 1 == 4,
            "normalizedHTML=>>>\(normalizedHTML)<<<"
        )
    }

    @Test("br-separated source content becomes one <p> per paragraph")
    func breakSeparatedSourceContentRendersIndentedParagraphs() async throws {
        // 书旗 hands the reader a chapter body whose only structure is `<br>` (its own 段評 JS
        // splits the same content on `/(<br\s*\/?>)/i`). Legado flattens `<br>` to "\n" and makes
        // one indented paragraph per line; keeping it as an inline break left the whole chapter as
        // a single CoreText paragraph, so only the first line was indented.
        let normalizedHTML = await ChapterFetcher.shared.buildRenderableNormalizedHTML(
            title: "第1章 只是吃个面",
            plainTextContent: "第一段。\n第二段。\n第三段。\n第四段。",
            rawHTMLContent: "第一段。<br>第二段。<br/>第三段。<BR />第四段。"
        )
        #expect(
            normalizedHTML.components(separatedBy: "<p>").count - 1 == 4,
            "normalizedHTML=>>>\(normalizedHTML)<<<"
        )
        #expect(
            !normalizedHTML.lowercased().contains("<br"),
            "normalizedHTML=>>>\(normalizedHTML)<<<"
        )
    }

    @Test("br inside authored block markup stays a soft line break")
    func breakInsideAuthoredBlockStaysSoftLineBreak() async throws {
        let normalizedHTML = await ChapterFetcher.shared.buildRenderableNormalizedHTML(
            title: "第一章",
            plainTextContent: "地址第一行\n地址第二行",
            rawHTMLContent: "<p>地址第一行<br>地址第二行</p>"
        )

        #expect(
            normalizedHTML.components(separatedBy: "<p>").count - 1 == 1,
            "normalizedHTML=>>>\(normalizedHTML)<<<"
        )
        #expect(
            normalizedHTML.lowercased().contains("<br"),
            "normalizedHTML=>>>\(normalizedHTML)<<<"
        )
    }

    @Test("plain source body keeps retained title artwork out of visible text",
          arguments: ["plain", "absent", "sanitizedEmpty"])
    func plainBodyWithRetainedSourceTitleArtwork(rawKind: String) async throws {
        // SVG shape captured from the source's qd_title_svg after its paragraph
        // switches were disabled. Book/chapter IDs and text are inert fixture values.
        let svg = #"<svg xmlns='http://www.w3.org/2000/svg' width='820' height='700' viewBox='0 0 120 104'><path d='M14 10 H106 a12 12 0 0 1 12 12 V60 a12 12 0 0 1 -12 12 H52 L34 92 V72 H14 a12 12 0 0 1 -12 -12 V22 a12 12 0 0 1 12 -12 Z' fill='#A9A9A9'/><text x='60' y='44' font-family='Arial,sans-serif' font-size='46' text-anchor='middle' dominant-baseline='middle' fill='#ffffff'>99</text></svg>"#
        let title = "第10章 看不见的地带"
        let config = #"{"style":"text","type":"qd","click":"showCmt(123,456,-1,999,'android-轻阅读','改版')"}"#
        let retainedTitle = title + "data:image/svg+xml;base64,"
            + Data(svg.utf8).base64EncodedString() + "," + config
        let prose = "第一段保留 <literal> 與 & 符號。\n第二段。"
        let content = title + "\n" + prose
        let raw: String? = switch rawKind {
        case "plain": title + "\n第一段。\n第二段。"
        case "sanitizedEmpty": "<script>discarded()</script>"
        default: nil
        }
        let html = await ChapterFetcher.shared.buildRenderableNormalizedHTML(
            title: retainedTitle,
            plainTextContent: content,
            rawHTMLContent: raw,
            reviewContext: .init(sourceName: "Fixture", sourceURL: "https://example.com")
        )
        let document = try SwiftSoup.parse(html)
        #expect(try document.title() == title)
        #expect(try document.select("h1").text() == title)
        #expect(try document.select("h1 a.yd-review-image img").size() == 1)
        #expect(try document.select("p").size() == 2)
        #expect(try document.select("p").first()?.text() == "第一段保留 <literal> 與 & 符號。")
        #expect(try document.select("p img").isEmpty())
    }

    @Test("leading title review image joins the chapter heading")
    func leadingTitleReviewImageJoinsChapterHeading() async throws {
        let svg = ##"<svg width="850" height="850" xmlns="http://www.w3.org/2000/svg"><rect width="850" height="850" rx="180" fill="#A9A9A9"/><text x="425" y="425">2</text></svg>"##
        let base64 = Data(svg.utf8).base64EncodedString()
        let clickConfig = #"{"style":"text","type":"qd","click":"showCmt(123, 456, -1, 999, 'ios', '改版')"}"#
        let titleBubble = "<img src=\"data:image/svg+xml;base64,\(base64),\(clickConfig)\">"
        let normalizedHTML = await ChapterFetcher.shared.buildRenderableNormalizedHTML(
            title: "第251章 找到剑虎兰龙雀的巫师剑买家！",
            plainTextContent: "莫泊桑家族的小公主看着洛克从外面走廊走来。",
            rawHTMLContent: "\(titleBubble)\n莫泊桑家族的小公主看着洛克从外面走廊走来。",
            reviewContext: ReaderHTMLUtilities.LegadoReviewContext(
                sourceName: "神魔小说",
                sourceURL: "https://shenmoxs.top"
            )
        )

        let h1Start = try #require(normalizedHTML.range(of: "<h1>"))
        let h1End = try #require(normalizedHTML.range(of: "</h1>", range: h1Start.upperBound..<normalizedHTML.endIndex))
        let headingHTML = String(normalizedHTML[h1Start.lowerBound..<h1End.upperBound])
        let bodyHTML = String(normalizedHTML[h1End.upperBound...])

        #expect(headingHTML.contains("第251章 找到剑虎兰龙雀的巫师剑买家！"))
        #expect(headingHTML.contains(#"class="yd-review-image""#))
        #expect(headingHTML.contains(#"data-yd-imgstyle="text""#))
        #expect(!bodyHTML.contains(#"class="yd-review-image""#))
        #expect(bodyHTML.contains("莫泊桑家族的小公主看着洛克从外面走廊走来。"))
    }

    @Test("standalone paragraph review anchors rejoin the preceding prose paragraph")
    func standaloneParagraphReviewAnchorsRejoinPrecedingParagraph() async throws {
        let svg = """
        <svg viewBox="5 14 45 36" xmlns="http://www.w3.org/2000/svg" width="180" height="144">
          <path d="M44 48 H20 V16 H44 Z" fill="none" stroke="#666"/>
          <text x="32" y="38" text-anchor="middle" font-size="18">12</text>
        </svg>
        """
        let base64 = Data(svg.utf8).base64EncodedString()
        func bubble(paragraphID: Int) -> String {
            let config = #"{"style":"text","type":"qd","click":"showCmt(123,456,\#(paragraphID),999)"}"#
            return #"<img src="data:image/svg+xml;base64,\#(base64),\#(config)">"#
        }

        // Some source chapters close each prose <p> before appending its review image. Without
        // structural repair, the anchor becomes an anonymous paragraph on the following line.
        let normalizedHTML = await ChapterFetcher.shared.buildRenderableNormalizedHTML(
            title: "第一章",
            plainTextContent: "第一段。\n第二段。",
            rawHTMLContent: """
            <p>第一段。</p>\(bubble(paragraphID: 1))
            <p>第二段。</p><p>\(bubble(paragraphID: 2))</p>
            """,
            reviewContext: ReaderHTMLUtilities.LegadoReviewContext(
                sourceName: "起点限免（同人小说网）",
                sourceURL: "https://m.qidian.com#同人小说网"
            )
        )
        // Held for the check: SwiftSoup's `parent()` is weak, so a released document's
        // elements lose their parents.
        let document = try SwiftSoup.parse(normalizedHTML)
        let anchors = try document.getElementsByTag("a").array().filter { $0.hasClass("yd-review-image") }
        #expect(anchors.count == 2, "normalizedHTML=>>>\(normalizedHTML)<<<")
        let parentTexts = try anchors.map { anchor -> String in
            let parent = try #require(anchor.parent())
            #expect(parent.tagName() == "p")
            return try parent.text().trimmingCharacters(in: .whitespacesAndNewlines)
        }
        #expect(
            parentTexts == ["第一段。", "第二段。"],
            "each review sits in the paragraph it follows: \(normalizedHTML)"
        )
    }

    // MARK: - Review pictures in the normalized chapter

    @Test("a FULL review card after an inline badge is marked as a full card")
    func fullReviewCardStartsSeparateParagraphAfterBadge() async throws {
        let cardSVG = #"<svg width="720" height="88" xmlns="http://www.w3.org/2000/svg"><text x="12" y="40">神评内容</text></svg>"#
        let base64 = Data(cardSVG.utf8).base64EncodedString()
        let clickConfig = #"{"style":"FULL","type":"qd","click":"showChapterComments(1,2)"}"#
        let cardImage = "<img src=\"data:image/svg+xml;base64,\(base64),\(clickConfig)\">"
        let normalizedHTML = await ChapterFetcher.shared.buildRenderableNormalizedHTML(
            title: "第一章",
            plainTextContent: "一段正文。",
            rawHTMLContent: "<div rs-native>一段正文。<comment count=\"81\" onPress=\"java.showReadingBrowser('https://m.qidian.com/comments?bookId=1&amp;chapterId=2&amp;paragraphId=1','起点段评')\"></comment>\(cardImage)</div>",
            reviewContext: ReaderHTMLUtilities.LegadoReviewContext(
                sourceName: "起点中文",
                sourceURL: "https://m.qidian.com/chapter/1/2"
            )
        )

        #expect(normalizedHTML.contains(#"data-yd-review-style="full""#))
    }

    /// A 熱評 card is only tappable if sanitizing turns it into a `ydreview://` review anchor;
    /// without one the card draws as a plain picture and a tap zooms it.
    /// Shape is 晴天起点's `createGod` FULL card — `js`-keyed click config, the site-relative
    /// `showCmt(url, stype)` its jsLib resolves itself, wrapped in a `<div rs-native>`.
    @Test("a FULL hot-review card is sanitized into a review anchor")
    func fullHotReviewCardStaysTappableThroughPagination() async throws {
        let cardSVG = #"<svg width="720" height="88" xmlns="http://www.w3.org/2000/svg"><text x="12" y="60">熱評內容</text></svg>"#
        let base64 = Data(cardSVG.utf8).base64EncodedString()
        let clickConfig = #"{"js":"showCmt('/comments?bookId=123&chapterId=456&paragraphId=7','段评' )","style":"FULL"}"#
        let card = "<img src=\"data:image/svg+xml;base64,\(base64),\(clickConfig)\">"
        let reviewContext = ReaderHTMLUtilities.LegadoReviewContext(
            sourceName: "🔅企点小说(禁止🚫分享)",
            sourceURL: "https://m.qidian.com#禁止外传"
        )

        let normalizedHTML = await ChapterFetcher.shared.buildRenderableNormalizedHTML(
            title: "第一章",
            plainTextContent: "一段正文。",
            rawHTMLContent: "<div rs-native>一段正文。</div><div rs-native>\(card)</div>",
            reviewContext: reviewContext
        )

        // Sanitizing produced the review anchor.
        #expect(
            normalizedHTML.contains(#"class="yd-review-image""#),
            "sanitizer dropped the review anchor: \(normalizedHTML.prefix(400))"
        )
    }

    @Test("FULL review cards keep newline-separated prose in <p> paragraphs")
    func fullReviewCardsPreserveNewlineParagraphGeometry() async throws {
        func card(_ text: String, paragraphID: Int) -> String {
            let svg = #"<svg width="1000" height="120" xmlns="http://www.w3.org/2000/svg"><text x="12" y="64">\#(text)</text></svg>"#
            let base64 = Data(svg.utf8).base64EncodedString()
            let clickConfig = #"{"style":"FULL","click":"showCmt('1','2','\#(paragraphID)',123,'dp')"}"#
            return "<img src=\"data:image/svg+xml;base64,\(base64),\(clickConfig)\">"
        }

        // 同人小說網的 data.content 是換行分段的純文字；熱評插在正文行後的新行，
        // 作者評論／本章討論則追加在章末。FULL 卡不能讓換行段落略過 <p> 正規化。
        let normalizedHTML = await ChapterFetcher.shared.buildRenderableNormalizedHTML(
            title: "第一章",
            plainTextContent: "第一段正文。\n第二段正文。\n第三段正文。",
            rawHTMLContent: [
                "第一段正文。",
                card("熱評", paragraphID: 1),
                "第二段正文。",
                "第三段正文。",
                card("作者評論", paragraphID: -10),
                card("本章討論", paragraphID: -1),
            ].joined(separator: "\n"),
            reviewContext: ReaderHTMLUtilities.LegadoReviewContext(
                sourceName: "起点限免（同人小说网）",
                sourceURL: "https://m.qidian.com#同人小说网"
            )
        )

        #expect(normalizedHTML.contains("<p>第一段正文。</p>"))
        #expect(normalizedHTML.contains("<p>第二段正文。</p>"))
        #expect(normalizedHTML.contains("<p>第三段正文。</p>"))
        #expect(!normalizedHTML.contains(#"<div data-yd-review-style="full">"#))
    }

    @Test("Qimo TEXT and FULL reviews keep CRLF-separated prose in <p> paragraphs")
    func qimoReviewsPreserveCRLFParagraphGeometry() async throws {
        func image(style: String, type: String, action: String) -> String {
            let svg = #"<svg width="1000" height="120" xmlns="http://www.w3.org/2000/svg"><text x="12" y="64">review</text></svg>"#
            let base64 = Data(svg.utf8).base64EncodedString()
            let config = #"{"style":"\#(style)","type":"\#(type)","click":"\#(action)"}"#
            return "<img src=\"data:image/svg+xml;base64,\(base64),\(config)\">"
        }

        let textReview = image(
            style: "TEXT",
            type: "qd",
            action: "showQdCmt('1033014772','794296040','1','1785687535633')"
        )
        let godReview = image(
            style: "FULL",
            type: "god",
            action: "showQdCmt('1033014772','794296040','3','1785687535633')"
        )
        let chapterReview = image(
            style: "FULL",
            type: "chapter",
            action: "showQdChapter('1033014772','794296040','1785687535633')"
        )
        let raw = [
            "洛城，秋。\(textReview)",
            "",
            "空洞的辦公室裡。",
            "",
            "中年醫生推了推眼鏡。",
            godReview,
            chapterReview,
        ].joined(separator: "\r\n")

        let normalizedHTML = await ChapterFetcher.shared.buildRenderableNormalizedHTML(
            title: "1、歸零",
            plainTextContent: "洛城，秋。\n空洞的辦公室裡。\n中年醫生推了推眼鏡。",
            rawHTMLContent: raw,
            reviewContext: ReaderHTMLUtilities.LegadoReviewContext(
                sourceName: "柒墨小说",
                sourceURL: "https://qimo.com"
            )
        )

        for paragraph in ["洛城，秋。", "空洞的辦公室裡。", "中年醫生推了推眼鏡。"] {
            #expect(normalizedHTML.contains("<p>\(paragraph)"))
        }
        #expect(normalizedHTML.components(separatedBy: #"data-yd-review-style="full""#).count - 1 == 2)
    }

    // MARK: - `<br>` paragraphs inside a container block

    /// Every case below was captured from a live source on 2026-08-23 (yckceo 合集 1234/1230/1189).
    /// They share one shape: the chapter's paragraphs are separated by `<br>`, and the fragment
    /// *also* carries one unrelated block element — the container the rule selected, a duplicate
    /// chapter heading, or a site-notice paragraph. Gating `<br>` promotion on "the fragment has
    /// no block tag at all" let that single element collapse the whole chapter into one CoreText
    /// paragraph, so only its first line kept `firstLineHeadIndent`.
    private func bodyParagraphs(
        title: String,
        rawHTMLContent: String,
        plainTextContent: String
    ) async throws -> [String] {
        let normalizedHTML = await ChapterFetcher.shared.buildRenderableNormalizedHTML(
            title: title,
            plainTextContent: plainTextContent,
            rawHTMLContent: rawHTMLContent
        )
        return try SwiftSoup.parse(normalizedHTML).select("p").array()
            .map { try $0.text().trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.hasSuffix("段。") }
    }

    @Test("br paragraphs inside the selected container block become <p> paragraphs")
    func breakParagraphsInsideContainerBlockStayIndented() async throws {
        // 笔迷读 (bimidu.com) — `#nr1@html` returns the container itself:
        // `<div id="nr1">…<br><br>…</div>`.
        let paragraphs = try await bodyParagraphs(
            title: "第一章",
            rawHTMLContent: "<div id=\"nr1\">第一段。<br>\n<br>第二段。<br>\n<br>第三段。</div>",
            plainTextContent: "第一段。\n第二段。\n第三段。"
        )
        #expect(paragraphs == ["第一段。", "第二段。", "第三段。"], "actual=\(paragraphs)")
    }

    @Test("a heading sibling does not cancel br paragraph promotion")
    func headingSiblingKeepsBreakParagraphPromotion() async throws {
        // 新笔趣阁 wap (wap.t965.com) — the content rule keeps the source's own `<h2>` title
        // above `<br>`-separated prose.
        let paragraphs = try await bodyParagraphs(
            title: "第一千九百八十一章",
            rawHTMLContent: "<h2>第一千九百八十一章 大结局</h2>\n第一段。<br>第二段。<br>第三段。",
            plainTextContent: "第一段。\n第二段。\n第三段。"
        )
        #expect(paragraphs == ["第一段。", "第二段。", "第三段。"], "actual=\(paragraphs)")
    }

    @Test("a site-notice paragraph does not cancel br paragraph promotion")
    func noticeParagraphKeepsBreakParagraphPromotion() async throws {
        // 笔趣阁 (biquluo.la) — a `<p>天才一秒记住本站地址…</p>` notice precedes the prose,
        // which is `<br>`-separated inside a `<div>`.
        let paragraphs = try await bodyParagraphs(
            title: "第一章",
            rawHTMLContent: "<p>天才一秒记住本站地址</p><div>第一段。<br>第二段。<br>第三段。</div>",
            plainTextContent: "第一段。\n第二段。\n第三段。"
        )
        #expect(paragraphs == ["第一段。", "第二段。", "第三段。"], "actual=\(paragraphs)")
    }

    @Test("authored <p> paragraphs keep their own br as a soft line break")
    func authoredParagraphStructureKeepsInteriorBreaks() async throws {
        // 七步阁 (m.qibuge.com) — real `<p>` paragraph structure with `<br>` used inside a
        // paragraph. Promotion must not fire there: `<p>` already declares the paragraph.
        let normalizedHTML = await ChapterFetcher.shared.buildRenderableNormalizedHTML(
            title: "第一章",
            plainTextContent: "第一段。\n第二段。",
            rawHTMLContent: "<p>第一段。<br>续行。</p><p>第二段。</p><p>第三段。</p>"
        )
        #expect(
            normalizedHTML.lowercased().contains("<br"),
            "normalizedHTML=>>>\(normalizedHTML)<<<"
        )
        #expect(
            normalizedHTML.components(separatedBy: "<p>").count - 1 == 3,
            "normalizedHTML=>>>\(normalizedHTML)<<<"
        )
    }

    // MARK: - OnlineChapterContentService cache-only test

    @Test("cache-only service reports missing content")
    func cacheOnlyReportsMissingContent() async throws {
        var book = ReadingBook(
            title: "線上書",
            source: "https://example.com/book",
            contentFilename: ""
        )
        book.isOnline = true
        book.bookSourceId = UUID()
        book.onlineChapters = [
            OnlineChapterRef(index: 0, title: "第一章", url: "https://example.com/1")
        ]

        let service = OnlineChapterContentService(book: book, store: nil)

        await #expect(throws: BookContentProviderError.contentNotCached(0)) {
            try await service.payload(at: 0, policy: .cacheOnly)
        }
    }
}
