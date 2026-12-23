import Foundation
import Testing
import UIKit
import YueduCoreText
@testable import yuedu_app

/// The legacy engine's string for an online chapter, rebuilt from the chapter as the browser
/// engine lays it out (`LegacyOnlineText`, PLAN 3-5a).
///
/// The expected strings are what the legacy builder (`OnlineProviderAttributedStringBuilder`)
/// built for each chapter on 2026-12-20, written down here so they outlast it. Each chapter
/// still goes through the fetcher, the adapter and the engine as the reader's would, so a
/// change on that path shows up here.
@Suite("Legacy online text", .serialized)
@MainActor
struct LegacyOnlineTextTests {
    enum Variant: String, Sendable {
        case plain, bubbles, hidden, split, top0, template, design, designSplit, vertical
    }

    enum Rules: String, Sendable {
        case presets, none
        var list: [ReplaceRule] { self == .presets ? ReplaceRuleStore.presetRules() : [] }
    }

    struct Golden: CustomTestStringConvertible, Sendable {
        let chapter: String
        let variant: Variant
        let rules: Rules
        let expected: String
        init(_ chapter: String, _ variant: Variant, rules: Rules = .presets, _ expected: String) {
            self.chapter = chapter
            self.variant = variant
            self.rules = rules
            self.expected = expected
        }
        var testDescription: String { "\(chapter) \(variant.rawValue) \(rules.rawValue)" }
    }

    static func settings(_ variant: Variant = .plain) -> ReaderRenderSettings {
        var settings = ReaderRenderSettings(
            theme: "paper", textColor: .black, backgroundColor: .white,
            fontSize: 17, lineHeightMultiple: 1.4, lineSpacing: 0, paragraphSpacing: 6,
            letterSpacing: 0, marginH: 12, marginV: 12, footerHeight: 24,
            contentInsets: UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        )
        settings.firstLineIndentEm = 2
        switch variant {
        case .plain: break
        case .bubbles: settings.dialogueBubbleStyle.isEnabled = true
        case .hidden: settings.chapterTitleStyle.visible = false
        case .split: settings.chapterTitleStyle.splitEnabled = true
        case .top0: settings.chapterTitleStyle.topSpacing = 0
        case .template:
            settings.chapterTitleStyle.advancedCSSEnabled = true
            settings.chapterTitleStyle = settings.chapterTitleStyle.sanitized()
        case .design:
            settings.chapterTitleStyle.advancedCSSEnabled = true
            settings.chapterTitleStyle.design = .default
        case .designSplit:
            settings.chapterTitleStyle.advancedCSSEnabled = true
            settings.chapterTitleStyle.design = .default
            settings.chapterTitleStyle.splitEnabled = true
        case .vertical: settings.writingMode = .verticalRTL
        }
        return settings
    }

    static let title = "第1章 出發"

    static let plain = """
    　　清晨的霧還沒散，他已經站在渡口。
    　　“你真的要走？”她問。

    　　他點頭：“船快來了。”他把行李放下，又說，“別送了。”
    「好吧。」她說，『那就路上小心。』
    最後一行沒有縮排，  中間有兩個半形空格。
    """

    static func review(_ count: Int) -> String {
        #"<comment count="\#(count)" onClick="java.startBrowser('https://example.com/r?p=\#(count)','段评')"/>"#
    }

    /// A chapter as `ChapterFetcher` caches it.
    static func chapterHTML(_ name: String) async throws -> String {
        let fetcher = ChapterFetcher.shared
        func raw(_ html: String) async -> String {
            await fetcher.buildRenderableNormalizedHTML(title: title, plainTextContent: "", rawHTMLContent: html)
        }
        func image(_ name: String) -> String { #"<img src="https://example.com/\#(name).jpg">"# }
        switch name {
        case "plain-basic":
            return fetcher.buildNormalizedHTML(title: title, content: plain, titleReviewHTML: nil)
        case "plain-title-review":
            return fetcher.buildNormalizedHTML(
                title: title, content: plain, titleReviewHTML: ReaderHTMLUtilities.rewriteReviewComments(review(7)))
        case "title-reviews3":
            return fetcher.buildNormalizedHTML(
                title: title, content: plain,
                titleReviewHTML: ReaderHTMLUtilities.rewriteReviewComments(review(7) + review(8) + review(9)))
        case "html-review":
            return await raw("<p>　　第一段有段評。\(review(3))</p><p>　　“第二段也有。”\(review(12))</p><p>　　第三段沒有。</p><p>\(review(1))</p>")
        case "html-review-dialogue":
            return await raw("<p>　　“你來了？”她問。\(review(2))他笑了：“嗯。”\(review(9))</p><p>　　“走吧。”\(review(1))</p>")
        case "html-list":
            return await raw("<p>清單：</p><ul><li>一</li><li>二</li></ul><ol><li>甲</li><li>乙</li></ol>")
        case "nested-two":
            return await raw("<ul><li>一<ul><li>子一</li><li>子二</li></ul></li><li>二</li></ul><p>後。</p>")
        case "li-blocks":
            return await raw("<ul><li><p>甲段</p><p>乙段</p></li><li>丙</li></ul><p>後。</p>")
        case "list-none":
            return await raw(#"<ul style="list-style:none"><li>甲</li></ul><ul><li style="list-style-type:none">乙</li></ul><p>尾。</p>"#)
        case "card":
            return await raw(#"<p>正文。<a href="ydreview://r?d=c" class="yd-review-image" data-yd-review-style="full"><img src="data:image/png;base64,CC"></a></p><p>後文。</p>"#)
        case "text-picture":
            return await raw(#"<p>正文。<a href="ydreview://r?d=p" class="yd-review-image"><img data-yd-imgstyle="text" src="data:image/png;base64,AA"></a></p><p>後文。</p>"#)
        case "br-end":
            return await raw("<p>段末換行<br></p><p>下一段。</p>")
        case "space-quote":
            return await raw("<p>他說 “你好” 然後 “再見” 走了。</p><p>尾。</p>")
        case "read-line":
            return await raw("<p>他說要去閱讀“好書”。</p><p>尾。</p>")
        case "pic-end":
            return await raw("<p>文字在前\(image("a"))</p><p>“對話。”他說。\(image("b"))“再說。”</p><p>“沒有圖。”她說。“好。”</p>")
        case "dialogue-heavy":
            return await raw("<p>　　“師兄，你又要閉關？”小師妹問。“嗯，”他點頭，“這次閉關十年。”</p><p>　　她愣了愣：“十年？”“對。”“那我……”“你好好修行。”</p><p>　　他轉身走了。</p>")
        case "mixed-div":
            return await raw("<div>開頭文字<p>段落</p>結尾文字</div><p>下一段。</p>")
        case "html-entities":
            return await raw("<p>A&amp;B &quot;引號&quot;  兩個空格　全形空格</p><p>   前導空白</p><p>結尾空白   </p>")
        case "html-headings":
            return await raw("<h2>小標題</h2><p>內文。</p><h3>更小</h3><p>再內文。</p><hr/><p>分隔線後。</p>")
        case "html-nested":
            return await raw("<div><div><p>巢狀<span><em>行內<strong>很深</strong></em></span>的字。</p></div><blockquote>引用一段。</blockquote></div>")
        case "blockquote-nested":
            return await raw("<blockquote><p>外層</p><blockquote><p>內層</p></blockquote></blockquote><p>後。</p>")
        case "hidden-attr":
            return await raw("<p hidden>隱藏屬性</p><p>顯示。</p>")
        case "span-block":
            return await raw(#"<p>前文<span style="display:block">區塊行內</span>後文</p><p>尾。</p>"#)
        case "image-only":
            return await raw("<p>\(image("a"))</p>")
        default:
            Issue.record("no chapter named \(name)")
            return ""
        }
    }

    nonisolated static let goldens: [Golden] = [
        .init("plain-basic", .plain, "\n第1章 出發\n清晨的霧還沒散，他已經站在渡口。\n\u{201C}你真的要走？\u{201D}她問。\n他點頭：\u{201C}船快來了。\u{201D}他把行李放下，又說，\u{201C}別送了。\u{201D}\n「好吧。」她說，『那就路上小心。』\n最後一行沒有縮排， 中間有兩個半形空格。\n"),
        .init("plain-basic", .bubbles, "\n第1章 出發\n清晨的霧還沒散，他已經站在渡口。\n\u{201C}你真的要走？\u{201D}\n她問。\n他點頭：\n\u{201C}船快來了。\u{201D}\n他把行李放下，又說，\n\u{201C}別送了。\u{201D}\n「好吧。」\n她說，\n『那就路上小心。』\n最後一行沒有縮排， 中間有兩個半形空格。\n"),
        .init("plain-basic", .hidden, "清晨的霧還沒散，他已經站在渡口。\n\u{201C}你真的要走？\u{201D}她問。\n他點頭：\u{201C}船快來了。\u{201D}他把行李放下，又說，\u{201C}別送了。\u{201D}\n「好吧。」她說，『那就路上小心。』\n最後一行沒有縮排， 中間有兩個半形空格。\n"),
        .init("plain-basic", .split, "\n第1章\n出發\n清晨的霧還沒散，他已經站在渡口。\n\u{201C}你真的要走？\u{201D}她問。\n他點頭：\u{201C}船快來了。\u{201D}他把行李放下，又說，\u{201C}別送了。\u{201D}\n「好吧。」她說，『那就路上小心。』\n最後一行沒有縮排， 中間有兩個半形空格。\n"),
        .init("plain-basic", .top0, "第1章 出發\n清晨的霧還沒散，他已經站在渡口。\n\u{201C}你真的要走？\u{201D}她問。\n他點頭：\u{201C}船快來了。\u{201D}他把行李放下，又說，\u{201C}別送了。\u{201D}\n「好吧。」她說，『那就路上小心。』\n最後一行沒有縮排， 中間有兩個半形空格。\n"),
        .init("plain-basic", .template, "\n第1章\n出發\n清晨的霧還沒散，他已經站在渡口。\n\u{201C}你真的要走？\u{201D}她問。\n他點頭：\u{201C}船快來了。\u{201D}他把行李放下，又說，\u{201C}別送了。\u{201D}\n「好吧。」她說，『那就路上小心。』\n最後一行沒有縮排， 中間有兩個半形空格。\n"),
        .init("plain-basic", .design, "\n第1章 出發\n清晨的霧還沒散，他已經站在渡口。\n\u{201C}你真的要走？\u{201D}她問。\n他點頭：\u{201C}船快來了。\u{201D}他把行李放下，又說，\u{201C}別送了。\u{201D}\n「好吧。」她說，『那就路上小心。』\n最後一行沒有縮排， 中間有兩個半形空格。\n"),
        .init("plain-basic", .designSplit, "\n第1章 出發\n清晨的霧還沒散，他已經站在渡口。\n\u{201C}你真的要走？\u{201D}她問。\n他點頭：\u{201C}船快來了。\u{201D}他把行李放下，又說，\u{201C}別送了。\u{201D}\n「好吧。」她說，『那就路上小心。』\n最後一行沒有縮排， 中間有兩個半形空格。\n"),
        .init("plain-basic", .vertical, "\n第1章 出發\n清晨的霧還沒散，他已經站在渡口。\n\u{201C}你真的要走？\u{201D}她問。\n他點頭：\u{201C}船快來了。\u{201D}他把行李放下，又說，\u{201C}別送了。\u{201D}\n「好吧。」她說，『那就路上小心。』\n最後一行沒有縮排， 中間有兩個半形空格。\n"),
        .init("html-review", .plain, "\n第1章 出發\n第一段有段評。\u{2060}\u{FFFC}\n\u{201C}第二段也有。\u{201D}\u{2060}\u{FFFC}\n第三段沒有。\n\u{2060}\u{FFFC}\n"),
        .init("html-review", .bubbles, "\n第1章 出發\n第一段有段評。\u{2060}\u{FFFC}\n\u{201C}第二段也有。\u{201D}\n\u{2060}\u{FFFC}\n第三段沒有。\n\u{2060}\u{FFFC}\n"),
        .init("plain-title-review", .plain, "\n第1章 出發\u{2009}\u{FFFC}\n清晨的霧還沒散，他已經站在渡口。\n\u{201C}你真的要走？\u{201D}她問。\n他點頭：\u{201C}船快來了。\u{201D}他把行李放下，又說，\u{201C}別送了。\u{201D}\n「好吧。」她說，『那就路上小心。』\n最後一行沒有縮排， 中間有兩個半形空格。\n"),
        .init("plain-title-review", .split, "\n第1章\n出發\u{2009}\u{FFFC}\n清晨的霧還沒散，他已經站在渡口。\n\u{201C}你真的要走？\u{201D}她問。\n他點頭：\u{201C}船快來了。\u{201D}他把行李放下，又說，\u{201C}別送了。\u{201D}\n「好吧。」她說，『那就路上小心。』\n最後一行沒有縮排， 中間有兩個半形空格。\n"),
        .init("plain-title-review", .template, "\n第1章\n出發\u{2009}\u{FFFC}\n清晨的霧還沒散，他已經站在渡口。\n\u{201C}你真的要走？\u{201D}她問。\n他點頭：\u{201C}船快來了。\u{201D}他把行李放下，又說，\u{201C}別送了。\u{201D}\n「好吧。」她說，『那就路上小心。』\n最後一行沒有縮排， 中間有兩個半形空格。\n"),
        .init("title-reviews3", .plain, "\n第1章 出發\u{2009}\u{FFFC}\u{2060}\u{FFFC}\u{2060}\u{FFFC}\n清晨的霧還沒散，他已經站在渡口。\n\u{201C}你真的要走？\u{201D}她問。\n他點頭：\u{201C}船快來了。\u{201D}他把行李放下，又說，\u{201C}別送了。\u{201D}\n「好吧。」她說，『那就路上小心。』\n最後一行沒有縮排， 中間有兩個半形空格。\n"),
        .init("html-review-dialogue", .bubbles, "\n第1章 出發\n\u{201C}你來了？\u{201D}\n她問。\u{2060}\u{FFFC}他笑了：\n\u{201C}嗯。\u{201D}\n\u{2060}\u{FFFC}\n\u{201C}走吧。\u{201D}\n\u{2060}\u{FFFC}\n"),
        .init("html-list", .plain, "\n第1章 出發\n清單：\n•\t\u{2009}一\n•\t\u{2009}二\n1.\t\u{2009}甲\n2.\t\u{2009}乙\n"),
        .init("nested-two", .plain, "\n第1章 出發\n•\t\u{2009}一•\t\u{2009}子一\n•\t\u{2009}子二\n•\t\u{2009}二\n後。\n"),
        .init("li-blocks", .plain, "\n第1章 出發\n•\t\u{2009}甲段\n乙段\n•\t\u{2009}丙\n後。\n"),
        .init("list-none", .plain, "\n第1章 出發\n•\u{2009}甲\n•\u{2009}乙\n尾。\n"),
        .init("card", .plain, "\n第1章 出發\n正文。\n\u{FFFC}\n後文。\n"),
        .init("text-picture", .plain, "\n第1章 出發\n正文。\u{2060}\u{FFFC}\n後文。\n"),
        .init("br-end", .plain, "\n第1章 出發\n段末換行\u{2028}下一段。\n"),
        .init("space-quote", .bubbles, "\n第1章 出發\n他說\n\u{201C}你好\u{201D}\n然後\n\u{201C}再見\u{201D}\n走了。\n尾。\n"),
        .init("read-line", .bubbles, "\n第1章 出發\n\u{201C}好書\u{201D}\n。\n尾。\n"),
        .init("pic-end", .bubbles, "\n第1章 出發\n文字在前\u{FFFC}\n\u{201C}對話。\u{201D}\n他說。\u{FFFC}\n\u{201C}再說。\u{201D}\n\u{201C}沒有圖。\u{201D}\n她說。\n\u{201C}好。\u{201D}\n"),
        .init("dialogue-heavy", .bubbles, "\n第1章 出發\n\u{201C}師兄，你又要閉關？\u{201D}\n小師妹問。\n\u{201C}嗯，\u{201D}\n他點頭，\n\u{201C}這次閉關十年。\u{201D}\n她愣了愣：\n\u{201C}十年？\u{201D}\u{201C}對。\u{201D}\u{201C}那我……\u{201D}\u{201C}你好好修行。\u{201D}\n他轉身走了。\n"),
        .init("mixed-div", .plain, "\n第1章 出發\n開頭文字\n段落\n結尾文字\n下一段。\n"),
        .init("html-entities", .plain, "\n第1章 出發\nA&B \u{201C}引號\u{201D} 兩個空格\u{3000}全形空格\n前導空白\n結尾空白\n"),
        .init("html-entities", .bubbles, "\n第1章 出發\nA&B\n\u{201C}引號\u{201D}\n兩個空格\u{3000}全形空格\n前導空白\n結尾空白\n"),
        .init("html-headings", .plain, "\n第1章 出發\n小標題\n內文。\n更小\n再內文。\n分隔線後。\n"),
        .init("html-nested", .plain, "\n第1章 出發\n巢狀行內很深的字。\n引用一段。\n"),
        .init("blockquote-nested", .plain, "\n第1章 出發\n外層\n內層\n後。\n"),
        .init("hidden-attr", .plain, "\n第1章 出發\n顯示。\n"),
        .init("span-block", .plain, "\n第1章 出發\n前文\n區塊行內\n後文\n尾。\n"),
        .init("image-only", .plain, "\n第1章 出發\n\u{FFFC}\n"),
        .init("html-headings", .plain, rules: .none, "\n第1章 出發\n小標題\n內文。\n更小\n再內文。\n\n分隔線後。\n"),
    ]

    /// The engine's text for a chapter, and the HTML it laid it out from.
    func layout(_ html: String, settings: ReaderRenderSettings, rules: [ReplaceRule]) async throws
        -> (html: String, text: String) {
        let adapter = OnlineBrowserLayoutResourceAdapter(provider: OneChapter(title: Self.title, html: html),
                                                         rules: { _ in rules })
        let additions = BrowserChapterAdditions(base: adapter, source: nil)
        let engine = BrowserLayoutPageEngine(resource: additions, settings: settings, mode: .browserAuto)
        additions.settings = { [weak engine] in engine?.renderSettings }
        adapter.settings = { [weak engine] in engine?.renderSettings }
        await engine.start(renderSize: CGSize(width: 300, height: 400), bookId: UUID().uuidString)
        defer { engine.cancelPendingWork() }
        let layout = try #require(engine.testLayout(for: 0))
        return (try await adapter.chapterHTML(at: 0), layout.sourceText)
    }

    // MARK: - The legacy builder's strings

    @Test("the legacy builder's string, rebuilt", arguments: goldens)
    func rebuildsTheLegacyString(_ golden: Golden) async throws {
        let settings = Self.settings(golden.variant)
        let rules = golden.rules.list
        let chapter = try await layout(try await Self.chapterHTML(golden.chapter), settings: settings, rules: rules)
        let rebuilt = try LegacyOnlineText.rebuilt(html: chapter.html, engineText: chapter.text,
                                                   settings: settings, rules: rules)
        // The legacy builder curled straight quotes and wrote U+2028 for a `<br>` and a space for
        // a no-break one; the engine keeps them as the source has them. Same length either way.
        #expect(Self.spelledAlike(rebuilt.text) == Self.spelledAlike(golden.expected))
        // With 對話氣泡 the other way, the string that setting gives (its rules read the lines it breaks).
        let other: Variant? = golden.variant == .plain ? .bubbles : golden.variant == .bubbles ? .plain : nil
        if let other = Self.goldens.first(where: { $0.chapter == golden.chapter && $0.rules == golden.rules && $0.variant == other }) {
            #expect(Self.spelledAlike(rebuilt.otherBubbles.first?.text ?? rebuilt.text) == Self.spelledAlike(other.expected))
        }
        #expect(rebuilt.divergences == 0)
        Self.expectMapsOnto(rebuilt, engineText: chapter.text)
    }

    static func spelledAlike(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { scalar -> Unicode.Scalar in
            switch scalar {
            case "\u{201C}", "\u{201D}": "\""
            case "\u{2018}", "\u{2019}": "'"
            case "\u{A0}": " "
            case "\u{2028}": "\n"
            default: scalar
            }
        }))
    }

    /// Each character both have is the same character, offsets run forward both ways, and an
    /// offset of a character both have goes there and back.
    static func expectMapsOnto(_ rebuilt: LegacyText, engineText: String,
                               sourceLocation: SourceLocation = #_sourceLocation) {
        let legacy = Array(spelledAlike(rebuilt.text).utf16)
        let engine = Array(spelledAlike(engineText).utf16)
        for run in rebuilt.runs {
            for k in 0..<run.length where legacy[run.legacy + k] != engine[run.engine + k] {
                Issue.record("legacy \(run.legacy + k) is not engine \(run.engine + k)", sourceLocation: sourceLocation)
                return
            }
            #expect(rebuilt.offset(forLegacy: run.legacy) == run.engine, sourceLocation: sourceLocation)
            #expect(rebuilt.legacyOffset(for: run.engine) == run.legacy, sourceLocation: sourceLocation)
        }
        let forward = (0...legacy.count).map(rebuilt.offset(forLegacy:))
        #expect(zip(forward, forward.dropFirst()).allSatisfy { $0 <= $1 }, sourceLocation: sourceLocation)
        #expect(forward.allSatisfy { (0...engine.count).contains($0) }, sourceLocation: sourceLocation)
        let back = (0...engine.count).map(rebuilt.legacyOffset(for:))
        #expect(zip(back, back.dropFirst()).allSatisfy { $0 <= $1 }, sourceLocation: sourceLocation)
        let ends = (0...legacy.count).map(rebuilt.endOffset(forLegacy:))
        #expect(zip(ends, ends.dropFirst()).allSatisfy { $0 <= $1 }, sourceLocation: sourceLocation)
        #expect(zip(ends, forward).allSatisfy { $0 <= $1 }, sourceLocation: sourceLocation)
    }

    // MARK: - Where the engine's text is not the walk's

    static let walked = """
    <html><body><article><h1 class="yd-chapter-title">第1章</h1>\
    <p>甲段落的文字。</p><p>乙段落的文字。</p><p>丙段落的文字。</p></article></body></html>
    """
    static let walkedLegacy = "\n第1章\n甲段落的文字。\n乙段落的文字。\n丙段落的文字。\n"

    func legacyOffset(of text: String, in string: String) throws -> Int {
        try #require((string as NSString).range(of: text).location != NSNotFound)
        return (string as NSString).range(of: text).location
    }

    @Test("the engine's text as the walk reads it")
    func sameText() throws {
        let engine = "第1章甲段落的文字。乙段落的文字。丙段落的文字。"
        let rebuilt = try LegacyOnlineText.rebuilt(html: Self.walked, engineText: engine, settings: Self.settings(), rules: [])
        #expect(rebuilt.text == Self.walkedLegacy)
        #expect(rebuilt.divergences == 0)
        Self.expectMapsOnto(rebuilt, engineText: engine)
    }

    @Test("a paragraph only the walk has stays in the legacy string")
    func engineLacksAParagraph() throws {
        let engine = "第1章甲段落的文字。丙段落的文字。"
        let rebuilt = try LegacyOnlineText.rebuilt(html: Self.walked, engineText: engine, settings: Self.settings(), rules: [])
        #expect(rebuilt.text == Self.walkedLegacy)
        #expect(rebuilt.divergences == 1)
        let third = try legacyOffset(of: "丙", in: rebuilt.text)
        #expect(rebuilt.offset(forLegacy: third) == (engine as NSString).range(of: "丙").location)
        #expect(rebuilt.offset(forLegacy: try legacyOffset(of: "乙", in: rebuilt.text))
            == (engine as NSString).range(of: "丙").location)
        Self.expectMapsOnto(rebuilt, engineText: engine)
    }

    @Test("a paragraph only the engine has stays out of it")
    func engineHasAnExtraParagraph() throws {
        let engine = "第1章甲段落的文字。多出來的一段文字。乙段落的文字。丙段落的文字。"
        let rebuilt = try LegacyOnlineText.rebuilt(html: Self.walked, engineText: engine, settings: Self.settings(), rules: [])
        #expect(rebuilt.text == Self.walkedLegacy)
        #expect(rebuilt.divergences == 1)
        #expect(rebuilt.offset(forLegacy: try legacyOffset(of: "乙", in: rebuilt.text))
            == (engine as NSString).range(of: "乙").location)
        Self.expectMapsOnto(rebuilt, engineText: engine)
    }

    @Test("a character each spells differently is the walk's, and the rest lines up")
    func oneCharacterDiffers() throws {
        let engine = "第1章甲段落的文字。乙段落的文学。丙段落的文字。"
        let rebuilt = try LegacyOnlineText.rebuilt(html: Self.walked, engineText: engine, settings: Self.settings(), rules: [])
        #expect(rebuilt.text == Self.walkedLegacy)
        #expect(rebuilt.divergences == 1)
        #expect(rebuilt.offset(forLegacy: try legacyOffset(of: "丙", in: rebuilt.text))
            == (engine as NSString).range(of: "丙").location)
        Self.expectMapsOnto(rebuilt, engineText: engine)
    }

    @Test("a title the engine spells differently keeps the body where it starts")
    func titleDiffers() throws {
        let engine = "第一章甲段落的文字。乙段落的文字。丙段落的文字。"
        // The presets run from the body's start: from the title's, 清除全形空格開頭 would take
        // out the line for 上距.
        let rebuilt = try LegacyOnlineText.rebuilt(html: Self.walked, engineText: engine, settings: Self.settings(),
                                                   rules: ReplaceRuleStore.presetRules())
        #expect(rebuilt.text == Self.walkedLegacy)
        #expect(rebuilt.divergences == 1)
        #expect(rebuilt.offset(forLegacy: try legacyOffset(of: "甲", in: rebuilt.text))
            == (engine as NSString).range(of: "甲").location)
        Self.expectMapsOnto(rebuilt, engineText: engine)
    }

    @Test("with no engine text every offset is the chapter's start")
    func emptyEngineText() throws {
        let rebuilt = try LegacyOnlineText.rebuilt(html: Self.walked, engineText: "", settings: Self.settings(), rules: [])
        #expect(rebuilt.text == Self.walkedLegacy)
        #expect(rebuilt.runs.isEmpty)
        #expect((0...(Self.walkedLegacy as NSString).length).allSatisfy { rebuilt.offset(forLegacy: $0) == 0 })
    }

    @Test("a short chapter with nothing in common is no chapter to map onto either")
    func unrelatedShortText() throws {
        let html = "<html><body><p>天地玄黃</p></body></html>"
        #expect(throws: LegacyText.Failure.unrelatedText) {
            try LegacyOnlineText.rebuilt(html: html, engineText: "請先登入", settings: Self.settings(), rules: [])
        }
    }

    @Test("another chapter's text is no chapter to map onto")
    func unrelatedText() throws {
        let walked = "　天地玄黃宇宙洪荒日月盈昃辰宿列張寒來暑往秋收冬藏閏餘成歲律呂調陽雲騰致雨露結為霜"
        let other = "　金生麗水玉出崑岡劍號巨闕珠稱夜光果珍李柰菜重芥薑海鹹河淡鱗潛羽翔龍師火帝鳥官人皇"
        func chapter(_ text: String) -> String {
            (0..<120).map { i in
                let start = text.index(text.startIndex, offsetBy: i % 20)
                return String(text[start...]) + String(text[..<start])
            }.joined()
        }
        let html = "<html><body>" + (0..<60).map { "<p>\(chapter(walked).prefix(100 + $0))</p>" }.joined() + "</body></html>"
        let clock = ContinuousClock()
        let start = clock.now
        #expect(throws: LegacyText.Failure.unrelatedText) {
            try LegacyOnlineText.rebuilt(html: html, engineText: String(chapter(other).prefix(6_000)),
                                         settings: Self.settings(), rules: [])
        }
        print("LegacyOnlineText unrelated 6k chapter gave up after \(clock.now - start)")
    }
}

private final class OneChapter: BookContentProvider, @unchecked Sendable {
    let title: String
    let html: String
    init(title: String, html: String) {
        self.title = title
        self.html = html
    }

    var totalChapters: Int { 1 }
    func chapterTitle(at index: Int) -> String { title }
    func contentForChapter(index: Int) async throws -> ChapterContentPayload {
        ChapterContentPayload(index: index, title: title, plainText: "", body: .html(html), sourceHref: nil)
    }
}
