import Combine
import Foundation
import Testing
import UIKit
import YueduCoreText
@testable import yuedu_app

/// A Markdown book on the browser engine (PLAN 4-1): its sections as HTML
/// (`MarkdownChapterHTML`), the legacy engine's string for each rebuilt over the engine's text
/// (`LegacyMarkdownText`), and the places the legacy engine saved, moved.
///
/// The expected strings are what the legacy builder (`MarkdownAttributedStringBuilder` through
/// `NodeAttributedStringRenderer`) built for each section on 2026-12-21, written down here so
/// they outlast it.
@Suite("Legacy Markdown text", .serialized)
@MainActor
struct LegacyMarkdownTextTests {
    typealias Online = LegacyOnlineTextTests

    enum Variant: String, Sendable {
        case plain, bubbles, hidden, top0, toTraditional, vertical, rules
    }

    struct Golden: CustomTestStringConvertible, Sendable {
        let document: String
        let variant: Variant
        let expected: String
        init(_ document: String, _ variant: Variant, _ expected: String) {
            self.document = document
            self.variant = variant
            self.expected = expected
        }
        var testDescription: String { "\(document) \(variant.rawValue)" }
    }

    static func settings(_ variant: Variant = .plain) -> ReaderRenderSettings {
        var settings = Online.settings(.plain)
        switch variant {
        case .plain, .rules: break
        case .bubbles: settings.dialogueBubbleStyle.isEnabled = true
        case .hidden: settings.chapterTitleStyle.visible = false
        case .top0: settings.chapterTitleStyle.topSpacing = 0
        case .toTraditional: settings.textConversion = .toTraditional
        case .vertical: settings.writingMode = .verticalRTL
        }
        return settings
    }

    static func rules(_ variant: Variant) -> [ReplaceRule] {
        variant == .rules ? ReplaceRuleStore.presetRules() : []
    }

    nonisolated static let documents: [String: String] = [
        "basic": """
        # 第一章 出發

        清晨的霧還沒散，他已經站在渡口。
        "你真的要走？"她問。

        他點頭："船快來了。"他把**行李**放下，又說，*"別送了。"*

        #### 小標題

        - 第一項
        - 第二項 `code` 在中間
        * 星號項

        1. 甲
        2. 乙
        10. 癸

        > 引用一段，
        > 第二行。

        ---

        ```
        程式碼 第一行
            縮排第二行
        ```

        最後一行有[連結](https://example.com/a?b=1&c=2)，  中間兩個空格。
        ![圖說](pic.png) 後面的字 <b>不是標籤</b> & 符號
        """,
        "h2": """
        ## 第二節 回家

        ##### 五級標題
        ###### 六級標題

        "對話一。"他說。"對話二。"她說。"對話三。"
        """,
        "noheading": """
        沒有標題的檔案。
        第二行接著。

        第二段。
        """,
        "simplified": """
        # 第三章 简体

        这是简体中文的句子，里面有“引号”和后面的字。
        """,
    ]

    nonisolated static let goldens: [Golden] = [
        .init("basic", .plain, "\n第一章 出發\n清晨的霧還沒散，他已經站在渡口。 \u{201C}你真的要走？\u{201D}她問。\n他點頭：\u{201C}船快來了。\u{201D}他把行李放下，又說，\u{201C}別送了。\u{201D}\n小標題\n\u{2022}\u{2009}第一項\n\u{2022}\u{2009}第二項 code 在中間\n\u{2022}\u{2009}星號項\n1.\u{2009}甲\n2.\u{2009}乙\n10.\u{2009}癸\n引用一段， 第二行。\n\n程式碼 第一行\n    縮排第二行\n最後一行有連結，  中間兩個空格。 !圖說 後面的字 <b>不是標籤</b> & 符號\n"),
        .init("basic", .bubbles, "\n第一章 出發\n清晨的霧還沒散，他已經站在渡口。 \n\u{201C}你真的要走？\u{201D}\n她問。\n他點頭：\n\u{201C}船快來了。\u{201D}\n他把行李放下，又說，\n\u{201C}別送了。\u{201D}\n小標題\n\u{2022}\u{2009}第一項\n\u{2022}\u{2009}第二項 code 在中間\n\u{2022}\u{2009}星號項\n1.\u{2009}甲\n2.\u{2009}乙\n10.\u{2009}癸\n引用一段， 第二行。\n\n程式碼 第一行\n    縮排第二行\n最後一行有連結，  中間兩個空格。 !圖說 後面的字 <b>不是標籤</b> & 符號\n"),
        .init("basic", .hidden, "清晨的霧還沒散，他已經站在渡口。 \u{201C}你真的要走？\u{201D}她問。\n他點頭：\u{201C}船快來了。\u{201D}他把行李放下，又說，\u{201C}別送了。\u{201D}\n小標題\n\u{2022}\u{2009}第一項\n\u{2022}\u{2009}第二項 code 在中間\n\u{2022}\u{2009}星號項\n1.\u{2009}甲\n2.\u{2009}乙\n10.\u{2009}癸\n引用一段， 第二行。\n\n程式碼 第一行\n    縮排第二行\n最後一行有連結，  中間兩個空格。 !圖說 後面的字 <b>不是標籤</b> & 符號\n"),
        .init("basic", .top0, "第一章 出發\n清晨的霧還沒散，他已經站在渡口。 \u{201C}你真的要走？\u{201D}她問。\n他點頭：\u{201C}船快來了。\u{201D}他把行李放下，又說，\u{201C}別送了。\u{201D}\n小標題\n\u{2022}\u{2009}第一項\n\u{2022}\u{2009}第二項 code 在中間\n\u{2022}\u{2009}星號項\n1.\u{2009}甲\n2.\u{2009}乙\n10.\u{2009}癸\n引用一段， 第二行。\n\n程式碼 第一行\n    縮排第二行\n最後一行有連結，  中間兩個空格。 !圖說 後面的字 <b>不是標籤</b> & 符號\n"),
        .init("basic", .toTraditional, "\n第一章 出發\n清晨的霧還沒散，他已經站在渡口。 \u{201C}你真的要走？\u{201D}她問。\n他點頭：\u{201C}船快來了。\u{201D}他把行李放下，又說，\u{201C}別送了。\u{201D}\n小標題\n\u{2022}\u{2009}第一項\n\u{2022}\u{2009}第二項 code 在中間\n\u{2022}\u{2009}星號項\n1.\u{2009}甲\n2.\u{2009}乙\n10.\u{2009}癸\n引用一段， 第二行。\n\n程式碼 第一行\n    縮排第二行\n最後一行有連結，  中間兩個空格。 !圖說 後面的字 <b>不是標籤</b> & 符號\n"),
        .init("basic", .vertical, "\n第一章 出發\n清晨的霧還沒散，他已經站在渡口。 \u{201C}你真的要走？\u{201D}她問。\n他點頭：\u{201C}船快來了。\u{201D}他把行李放下，又說，\u{201C}別送了。\u{201D}\n小標題\n\u{2022}\u{2009}第一項\n\u{2022}\u{2009}第二項 code 在中間\n\u{2022}\u{2009}星號項\n1.\u{2009}甲\n2.\u{2009}乙\n10.\u{2009}癸\n引用一段， 第二行。\n\n程式碼 第一行\n    縮排第二行\n最後一行有連結，  中間兩個空格。 !圖說 後面的字 <b>不是標籤</b> & 符號\n"),
        .init("basic", .rules, "\n第一章 出發\n清晨的霧還沒散，他已經站在渡口。 \u{201C}你真的要走？\u{201D}她問。\n他點頭：\u{201C}船快來了。\u{201D}他把行李放下，又說，\u{201C}別送了。\u{201D}\n小標題\n\u{2022}\u{2009}第一項\n\u{2022}\u{2009}第二項 code 在中間\n\u{2022}\u{2009}星號項\n1.\u{2009}甲\n2.\u{2009}乙\n10.\u{2009}癸\n引用一段， 第二行。\n\n程式碼 第一行\n縮排第二行\n最後一行有連結，  中間兩個空格。 !圖說 後面的字 <b>不是標籤</b> & 符號\n"),
        .init("h2", .plain, "第二節 回家\n五級標題\n六級標題\n\u{201C}對話一。\u{201D}他說。\u{201D}對話二。\u{201D}她說。\u{201D}對話三。\u{201D}\n"),
        .init("h2", .bubbles, "第二節 回家\n五級標題\n六級標題\n\u{201C}對話一。\u{201D}\n他說。\u{201D}對話二。\u{201D}她說。\u{201D}對話三。\u{201D}\n"),
        .init("h2", .hidden, "第二節 回家\n五級標題\n六級標題\n\u{201C}對話一。\u{201D}他說。\u{201D}對話二。\u{201D}她說。\u{201D}對話三。\u{201D}\n"),
        .init("noheading", .plain, "\n書名\n沒有標題的檔案。 第二行接著。\n第二段。\n"),
        .init("noheading", .hidden, "沒有標題的檔案。 第二行接著。\n第二段。\n"),
        .init("simplified", .plain, "\n第三章 简体\n这是简体中文的句子，里面有\u{201C}引号\u{201D}和后面的字。\n"),
        .init("simplified", .toTraditional, "\n第三章 簡體\n這是簡體中文的句子，裡面有\u{201C}引號\u{201D}和後面的字。\n"),
        .init("simplified", .rules, "\n第三章 简体\n这是简体中文的句子，里面有\u{201C}引号\u{201D}和后面的字。\n"),
    ]

    static func sections(_ name: String) throws -> [MarkdownSection] {
        let markdown = try #require(documents[name])
        return MarkdownSectionParser.sections(from: markdown, fallbackTitle: "書名")
    }

    /// The engine laying out `sections` through the adapter, as the reader's does.
    func engine(_ adapter: MarkdownBrowserLayoutResourceAdapter, settings: ReaderRenderSettings) async
        -> BrowserLayoutPageEngine {
        let delegate = CoreTextPageEngine(
            attributedBuilder: MockAttributedStringBuilder(texts: ["Legacy must not build this"]),
            renderSettings: settings,
            offsetStore: CharOffsetStore(directoryURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("legacy-markdown-\(UUID().uuidString)"))
        )
        let engine = BrowserLayoutPageEngine(resource: adapter, delegate: delegate, settings: settings, mode: .browserAuto)
        adapter.settings = { [weak engine] in engine?.renderSettings }
        await engine.start(renderSize: CGSize(width: 300, height: 400), bookId: UUID().uuidString)
        return engine
    }

    // MARK: - The legacy builder's strings

    @Test("the legacy builder's string, rebuilt", arguments: goldens)
    func rebuildsTheLegacyString(_ golden: Golden) async throws {
        let settings = Self.settings(golden.variant)
        let rules = Self.rules(golden.variant)
        let adapter = MarkdownBrowserLayoutResourceAdapter(sections: try Self.sections(golden.document), rules: { rules })
        let engine = await engine(adapter, settings: settings)
        defer { engine.cancelPendingWork() }
        #expect(engine.choice(for: 0)?.isBrowser == true, "the browser engine lays the section out")
        let text = try #require(engine.testLayout(for: 0)).sourceText
        let rebuilt = try #require(try adapter.legacyText(forChapter: 0, engineText: text))
        #expect(rebuilt.text == golden.expected)
        #expect(rebuilt.divergences == 0)
        Online.expectMapsOnto(rebuilt, engineText: text)
    }

    // MARK: - The chapter

    @Test("a section's HTML: its title a heading of its level, lists with their numbers, text escaped, 繁簡 after the rules")
    func sectionHTML() throws {
        let basic = try #require(try Self.sections("basic").first)
        let html = MarkdownChapterHTML.html(section: basic, rules: [], conversion: .original)
        #expect(html.contains("<h1 class=\"\(MarkdownChapterHTML.titleClass)\">第一章 出發</h1>"))
        #expect(html.contains("<h4>小標題</h4>"))
        #expect(html.contains("<ul><li>第一項</li><li>第二項 code 在中間</li><li>星號項</li></ul>"))
        #expect(html.contains("<ol><li value=\"1\">甲</li><li value=\"2\">乙</li><li value=\"10\">癸</li></ol>"))
        #expect(html.contains("<blockquote><p>引用一段， 第二行。</p></blockquote><hr>"))
        #expect(html.contains("<pre>程式碼 第一行\n    縮排第二行</pre>"))
        #expect(html.contains("<a href=\"https://example.com/a?b=1&amp;c=2\">連結</a>"))
        #expect(html.contains("&lt;b&gt;不是標籤&lt;/b&gt; &amp; 符號"), "markup in the text shows as text")
        #expect(html.contains("<strong>行李</strong>") && html.contains("<em>&quot;別送了。&quot;</em>"))

        let simplified = try #require(try Self.sections("simplified").first)
        let rule = ReplaceRule(name: "t", pattern: "简体", replacement: "简单", isRegex: false, sortOrder: 1)
        let converted = MarkdownChapterHTML.html(section: simplified, rules: [rule], conversion: .toTraditional)
        #expect(converted.contains("<h1 class=\"\(MarkdownChapterHTML.titleClass)\">第三章 簡體</h1>"),
                "the title is no rule input")
        #expect(converted.contains("這是簡單中文的句子"), "the rule as written, then 繁簡")
    }

    @Test("the look follows 章節標題樣式: size, spacing, a picked font at its weight, hidden with 顯示標題 off")
    func stylesheet() {
        var settings = Self.settings()
        settings.chapterTitleStyle.size = 30
        settings.chapterTitleStyle.topSpacing = 40
        settings.chapterTitleStyle.bottomSpacing = 20
        let css = MarkdownChapterHTML.stylesheet(for: settings)
        let title = "h1.\(MarkdownChapterHTML.titleClass) {"
        let rule = css.components(separatedBy: "\n").first { $0.hasPrefix(title) } ?? ""
        #expect(rule.contains("font-size: 30.000px") && rule.contains("text-align: center"))
        #expect(rule.contains("margin-block-start: 40.000px"))
        #expect(rule.contains("margin-block-end: \(ReaderStyleSheet.number(20 - settings.paragraphSpacing))px"),
                "the engine's 段距 after the block is taken back")
        #expect(!rule.contains("font-family") && !rule.contains("display: none"))
        #expect(css.contains("body { text-indent: 0; }"))

        settings.chapterTitleStyle.visible = false
        let hidden = MarkdownChapterHTML.stylesheet(for: settings)
        #expect(hidden.contains("display: none") && hidden.contains("h1 { display: none; }"))
    }

    @Test("a section is written once for its layout, and again when its rules or 繁簡 change")
    func writtenOncePerLayout() async throws {
        let rules = RuleBox()
        let adapter = MarkdownBrowserLayoutResourceAdapter(sections: try Self.sections("simplified"), rules: { rules.value })
        let engine = await engine(adapter, settings: Self.settings())
        defer { engine.cancelPendingWork() }
        #expect(engine.chapterText(forSpine: 0)?.contains("这是简体中文") == true)
        #expect(adapter.testPreparationCounts[0] == 1)

        rules.value = [ReplaceRule(name: "t", pattern: "句子", replacement: "話", isRegex: false, sortOrder: 1)]
        #expect(try await adapter.chapterHTML(at: 0).contains("中文的話"))
        #expect(adapter.testPreparationCounts[0] == 2)
        _ = try await adapter.chapterHTML(at: 0)
        #expect(adapter.testPreparationCounts[0] == 2, "nothing it depends on changed")

        engine.updateRenderSettings(Self.settings(.toTraditional))
        #expect(try await adapter.chapterHTML(at: 0).contains("這是簡體中文的話"))
        #expect(adapter.testPreparationCounts[0] == 3)
    }

    // MARK: - The book

    @Test("a Markdown book and a TXT one count their places in the browser engine's text; an EPUB not")
    func offsetSpace() {
        func book(_ filename: String, _ kind: BookPipelineKind = .txt) -> ReadingBook {
            var book = ReadingBook(title: "書", author: "作者", source: "local", contentFilename: filename)
            book.contentPipelineKind = kind
            return book
        }
        #expect(book("A.md").currentOffsetSpace == OffsetSpace.browserText)
        #expect(book("A.MARKDOWN").currentOffsetSpace == OffsetSpace.browserText)
        #expect(book("A.md").isMarkdown && !book("A.txt").isMarkdown)
        #expect(book("A.txt").currentOffsetSpace == OffsetSpace.browserText)
        #expect(book("A.epub", .epub).currentOffsetSpace == nil)
    }

    @Test("the reader's renderer lays the book out with the browser engine, its text for search and AI from the blocks")
    func loadedOnTheBrowserEngine() async throws {
        let builder = MarkdownAttributedStringBuilder(markdown: try #require(Self.documents["basic"]),
                                                      fallbackTitle: "書名", replaceRules: [])
        let renderer = EPUBPageRenderer()
        var laidOut: [Int] = []
        renderer.loadMarkdown(builder: builder, bookIdentifier: UUID().uuidString,
                              renderSize: CGSize(width: 300, height: 400), settings: Self.settings(),
                              movesLegacyText: { spine, _ in laidOut.append(spine) })
        let engine = try #require(renderer.engine as? BrowserLayoutPageEngine)
        defer { engine.cancelPendingWork() }
        #expect(renderer.loadedMarkdownBuilder != nil)
        for await ready in renderer.$isCoreTextReady.values where ready { break }
        let outcome = await engine.preloadChapter(at: 0)
        #expect(engine.choice(for: 0)?.isBrowser == true, "\(outcome)")
        // Each chapter laid out is handed over to move the places the legacy engine saved in it.
        #expect(laidOut.contains(0))
        let text = try #require(await renderer.localChapterText(at: 0).text)
        #expect(text.contains("• 第一項") && !text.contains("**") && !text.contains("# "))

        let source = MarkdownChapterTextSource(sections: builder.sections, rules: { [] })
        #expect(await source.localChapterText(at: 0, applyingReplaceRules: true).text == "清晨的霧還沒散，他已經站在渡口。 \"你真的要走？\"她問。\n他點頭：\"船快來了。\"他把行李放下，又說，\"別送了。\"\n小標題\n• 第一項\n• 第二項 code 在中間\n• 星號項\n1. 甲\n2. 乙\n10. 癸\n引用一段， 第二行。\n程式碼 第一行\n    縮排第二行\n最後一行有連結，  中間兩個空格。 !圖說 後面的字 <b>不是標籤</b> & 符號")
    }

    // MARK: - Places the legacy engine saved

    @Test("an engine of its own gives a section's text and legacy string, the reader's engine untouched")
    func legacyChapterApart() async throws {
        let builder = MarkdownAttributedStringBuilder(markdown: try #require(Self.documents["basic"]),
                                                      fallbackTitle: "書名", replaceRules: [])
        // The store's rules, as the reader's own adapter reads them.
        let adapter = MarkdownBrowserLayoutResourceAdapter(sections: builder.sections)
        let engine = await engine(adapter, settings: Self.settings())
        defer { engine.cancelPendingWork() }
        let text = try #require(engine.chapterText(forSpine: 0))

        let renderer = EPUBPageRenderer()
        let apart = try #require(await renderer.legacyMarkdownChapter(
            builder: builder, bookIdentifier: UUID().uuidString, renderSize: CGSize(width: 300, height: 400),
            settings: Self.settings(), spine: 0))
        #expect(apart.engineText == text)
        #expect(apart.legacy.text == (try adapter.legacyText(forChapter: 0, engineText: text))?.text)
        #expect(renderer.engine == nil, "nothing published")
    }

    @Test("a saved place moves to the same words in the engine's text before the reader restores it")
    func savedPlaceMoves() async throws {
        let builder = MarkdownAttributedStringBuilder(markdown: try #require(Self.documents["basic"]),
                                                      fallbackTitle: "書名", replaceRules: [])
        let folder = try LegacyOnlinePositionTests.Folder()
        let bookId = UUID().uuidString
        let legacy = try #require(Self.goldens.first { $0.document == "basic" && $0.variant == .plain }).expected
        let saved = (legacy as NSString).range(of: "引用一段").location
        await folder.store.save(CoreTextReadingPosition(spineIndex: 0, charOffset: saved), for: bookId)

        let renderer = EPUBPageRenderer()
        let moved = await LegacyPosition.convertSavedPosition(bookId: bookId, positions: folder.store) { spine in
            await renderer.legacyMarkdownChapter(builder: builder, bookIdentifier: bookId,
                                                 renderSize: CGSize(width: 300, height: 400),
                                                 settings: Self.settings(), spine: spine)?.legacy
        }
        #expect(moved)
        let place = try #require(folder.store.loadSync(for: bookId))
        let apart = try #require(await renderer.legacyMarkdownChapter(
            builder: builder, bookIdentifier: bookId, renderSize: CGSize(width: 300, height: 400),
            settings: Self.settings(), spine: 0))
        #expect(place.charOffset == (apart.engineText as NSString).range(of: "引用一段").location)
        #expect(folder.store.offsetSpace(for: bookId) == OffsetSpace.browserText)
    }
}

private final class RuleBox: @unchecked Sendable {
    var value: [ReplaceRule] = []
}
