import Combine
import Foundation
import Testing
import UIKit
import YueduCoreText
@testable import yuedu_app

/// A TXT book on the browser engine (PLAN 4-2): its chapters as HTML (`TXTChapterHTML`), the
/// legacy engine's string for each rebuilt over the engine's text (`LegacyTXTText`), the engine's
/// text known without a layout (`TXTEngineChapterText`), and the places the legacy engine saved,
/// moved.
///
/// The expected strings are what the legacy builder (`TXTLazyAttributedStringBuilder`) built for
/// each chapter on 2026-12-21, under the replace rules a new install has, written down here so
/// they outlast it.
@Suite("Legacy TXT text", .serialized)
@MainActor
struct LegacyTXTTextTests {
    typealias Online = LegacyOnlineTextTests

    enum Variant: String, Sendable {
        case plain, bubbles, hidden, top0, toTraditional, vertical, split, template, design, designBubbles
    }

    struct Golden: CustomTestStringConvertible, Sendable {
        let document: String
        let chapter: Int
        let variant: Variant
        let expected: String
        init(_ document: String, _ chapter: Int, _ variant: Variant, _ expected: String) {
            self.document = document
            self.chapter = chapter
            self.variant = variant
            self.expected = expected
        }
        var testDescription: String { "\(document)#\(chapter) \(variant.rawValue)" }
    }

    static func settings(_ variant: Variant = .plain) -> ReaderRenderSettings {
        var settings = Online.settings(.plain)
        switch variant {
        case .plain: break
        case .bubbles: settings.dialogueBubbleStyle.isEnabled = true
        case .hidden: settings.chapterTitleStyle.visible = false
        case .top0: settings.chapterTitleStyle.topSpacing = 0
        case .toTraditional: settings.textConversion = .toTraditional
        case .vertical: settings.writingMode = .verticalRTL
        case .split: settings.chapterTitleStyle.splitEnabled = true
        case .template:
            settings.chapterTitleStyle.advancedCSSEnabled = true
            settings.chapterTitleStyle = settings.chapterTitleStyle.sanitized()
        case .design, .designBubbles:
            settings.chapterTitleStyle.advancedCSSEnabled = true
            settings.chapterTitleStyle.design = .default
            settings.dialogueBubbleStyle.isEnabled = variant == .designBubbles
        }
        return settings
    }

    /// The rules a new install has (`ReplaceRuleStore`), which the expected strings were built under.
    nonisolated static let rules = ReplaceRuleStore.presetRules()

    nonisolated static let documents: [String: String] = [
        "basic": """
        第一章 出發
        　　清晨的霧還沒散，他已經站在渡口。
        "你真的要走？"她問。

        他點頭：「船快來了。」他把行李放下，又說，「別送了。」
        中間  兩個空格，\t還有定位字元。
        最後一行 & <b>不是標籤</b>
        第二章 回家
        　　回家的路很長。
        """,
        "aozora": """
        第一章　青空
        私《わたし》は｜東京《とうきょう》へ行った。
        ［＃改ページ］
        ［＃ここから２字下げ］
        字下げの段落。
        ［＃ここで字下げ終わり］
        漢字《かんじ》が二つ、二《ふた》つ。
        第二章　終わり
        おわり。
        """,
        "simplified": """
        第一章 简体
        这是简体中文的句子，里面有“引号”和后面的字。
        第二章 结束
        后来的事。
        """,
        "quoted": """
        第一章 他說：「走。」
        「對話一。」旁白。"直引號"之後。
        　　前面有全形空格的「對話二。」
        第二章 尾
        完。
        """,
        "preface": """
        這是沒有章名的開頭一段。
        第二行。
        第一章 正文
        正文開始。
        """,
    ]

    nonisolated static let basicBody = "清晨的霧還沒散，他已經站在渡口。\n\"你真的要走？\"她問。\n他點頭：「船快來了。」他把行李放下，又說，「別送了。」\n中間  兩個空格，\u{9}還有定位字元。\n最後一行 & <b>不是標籤</b>\n"

    nonisolated static let goldens: [Golden] = [
        .init("basic", 0, .plain, "\n第一章 出發\n" + basicBody),
        .init("basic", 0, .bubbles, "\n第一章 出發\n清晨的霧還沒散，他已經站在渡口。\n\"你真的要走？\"她問。\n他點頭：\n「船快來了。」\n他把行李放下，又說，\n「別送了。」\n中間  兩個空格，\u{9}還有定位字元。\n最後一行 & <b>不是標籤</b>\n"),
        .init("basic", 0, .hidden, basicBody),
        .init("basic", 0, .top0, "第一章 出發\n" + basicBody),
        .init("basic", 0, .vertical, "\n第一章 出發\n" + basicBody),
        .init("basic", 0, .split, "\n第一章\n出發\n" + basicBody),
        .init("basic", 0, .template, "\n第一章\n出發\n" + basicBody),
        .init("basic", 0, .design, "\n第一章 出發\n" + basicBody),
        .init("basic", 1, .plain, "\n第二章 回家\n回家的路很長。\n"),
        .init("aozora", 0, .plain, "\n第一章\u{3000}青空\n私は東京へ行った。\n\n\n字下げの段落。\n\n漢字が二つ、二つ。\n"),
        .init("simplified", 0, .plain, "\n第一章 简体\n这是简体中文的句子，里面有\u{201C}引号\u{201D}和后面的字。\n"),
        .init("simplified", 0, .toTraditional, "\n第一章 簡體\n這是簡體中文的句子，裡面有\u{201C}引號\u{201D}和後面的字。\n"),
        .init("quoted", 0, .bubbles, "\n第一章 他說：\n「走。」\n「對話一。」\n旁白。\"直引號\"之後。\n前面有全形空格的\n「對話二。」\n"),
        .init("quoted", 0, .design, "\n第一章 他說：「走。」\n「對話一。」旁白。\"直引號\"之後。\n前面有全形空格的「對話二。」\n"),
        .init("quoted", 0, .designBubbles, "\n第一章 他說：「走。」\n「對話一。」\n旁白。\"直引號\"之後。\n前面有全形空格的\n「對話二。」\n"),
        .init("preface", 0, .plain, "\nPreface\n這是沒有章名的開頭一段。\n第二行。\n"),
        .init("preface", 1, .plain, "\n第一章 正文\n正文開始。\n"),
    ]

    static func chapters(_ name: String) throws -> TXTBookChapters {
        let text = try #require(documents[name])
        return TXTBookChapters(text: text, chapterIndexes: TXTChapterParser.parseChapterIndexes(text, bookTitle: "書名"))
    }

    /// The engine laying out `chapters` through the adapter, as the reader's does.
    func engine(_ adapter: TXTBrowserLayoutResourceAdapter, settings: ReaderRenderSettings) async -> BrowserLayoutPageEngine {
        let engine = BrowserLayoutPageEngine(resource: adapter, settings: settings, mode: .browserAuto)
        adapter.settings = { [weak engine] in engine?.renderSettings }
        await engine.start(renderSize: CGSize(width: 300, height: 400), bookId: UUID().uuidString)
        return engine
    }

    // MARK: - The legacy builder's strings

    @Test("the legacy builder's string, rebuilt; the engine's text as known without a layout", arguments: goldens)
    func rebuildsTheLegacyString(_ golden: Golden) async throws {
        let settings = Self.settings(golden.variant)
        let chapters = try Self.chapters(golden.document)
        let adapter = TXTBrowserLayoutResourceAdapter(chapters: chapters, rules: { Self.rules })
        let engine = await engine(adapter, settings: settings)
        defer { engine.cancelPendingWork() }
        _ = await engine.preloadChapter(at: golden.chapter)
        #expect(engine.choice(for: golden.chapter)?.isBrowser == true, "the browser engine lays the chapter out")
        let text = try #require(engine.testLayout(for: golden.chapter)).sourceText
        let rebuilt = try #require(try adapter.legacyText(forChapter: golden.chapter, engineText: text))
        #expect(rebuilt.text == golden.expected)
        // With 對話氣泡 the other way, the string that setting gives.
        let others: [Variant: Variant] = [.plain: .bubbles, .bubbles: .plain, .design: .designBubbles, .designBubbles: .design]
        if let other = Self.goldens.first(where: {
            $0.document == golden.document && $0.chapter == golden.chapter && $0.variant == others[golden.variant]
        }) {
            #expect((rebuilt.otherBubbles.first?.text ?? rebuilt.text) == other.expected)
        }
        #expect(rebuilt.divergences == 0)
        Online.expectMapsOnto(rebuilt, engineText: text)
        let known = try await TXTEngineChapterText.chapter(golden.chapter, of: chapters, settings: settings, rules: Self.rules)
        #expect(known?.text == text, "a re-split of the chapter index reads places by this text")
    }

    /// What the TXT re-split's legacy builder, never sized, built: no 對話氣泡 break (its pass
    /// plans against the column), the title as in a reader; v5/v6 showed 青空文庫 markup as text.
    nonisolated static let unsizedGoldens: [(document: String, chapter: Int, variant: Variant, parsesAozoraMarkup: Bool,
                                             expected: String)] = [
        ("basic", 0, .plain, true, "\n第一章 出發\n" + basicBody),
        ("basic", 0, .bubbles, true, "\n第一章 出發\n" + basicBody),
        ("basic", 0, .split, true, "\n第一章\n出發\n" + basicBody),
        ("basic", 0, .design, true, "\n第一章 出發\n" + basicBody),
        ("basic", 0, .hidden, true, basicBody),
        ("basic", 0, .plain, false, "\n第一章 出發\n" + basicBody),
        ("aozora", 0, .plain, true, "\n第一章\u{3000}青空\n私は東京へ行った。\n\n\n字下げの段落。\n\n漢字が二つ、二つ。\n"),
        ("aozora", 0, .plain, false, "\n第一章\u{3000}青空\n私《わたし》は｜東京《とうきょう》へ行った。\n［＃改ページ］\n"
            + "［＃ここから２字下げ］\n字下げの段落。\n［＃ここで字下げ終わり］\n漢字《かんじ》が二つ、二《ふた》つ。\n"),
        ("aozora", 1, .plain, false, "\n第二章\u{3000}終わり\nおわり。\n"),
    ]

    @Test("the legacy string a TXT re-split reads a legacy place in, as its unsized builder made it")
    func rebuildsTheUnsizedLegacyString() async throws {
        for golden in Self.unsizedGoldens {
            let built = try await LegacyTXTText.unsizedString(
                golden.chapter, of: try Self.chapters(golden.document), parsesAozoraMarkup: golden.parsesAozoraMarkup,
                settings: Self.settings(golden.variant), rules: Self.rules)
            #expect(built == golden.expected,
                    "\(golden.document)#\(golden.chapter) \(golden.variant.rawValue) parses=\(golden.parsesAozoraMarkup)")
        }
    }

    // MARK: - The chapter

    @Test("a chapter's HTML: its title a heading, a paragraph per line, text escaped, a ruby with its reading")
    func chapterHTML() async throws {
        let adapter = TXTBrowserLayoutResourceAdapter(chapters: try Self.chapters("basic"), rules: { [] })
        adapter.settings = { Self.settings() }
        let html = try await adapter.chapterHTML(at: 0)
        #expect(html.contains("<h1"))
        #expect(html.contains("<p>清晨的霧還沒散，他已經站在渡口。</p>"))
        #expect(html.contains("<p>最後一行 &amp; &lt;b&gt;不是標籤&lt;/b&gt;</p>"))
        #expect(html.contains("中間  兩個空格，\t還有定位字元。"), "white space as the file has it")
        #expect(!html.contains("<p></p>"), "a blank line is no paragraph")
        #expect(TXTChapterHTML.stylesheet.contains("pre-wrap"))

        let aozora = TXTBrowserLayoutResourceAdapter(chapters: try Self.chapters("aozora"), rules: { [] })
        aozora.settings = { Self.settings() }
        let ruby = try await aozora.chapterHTML(at: 0)
        #expect(ruby.contains("<ruby>私<rt>わたし</rt></ruby>"))
        #expect(ruby.contains("<ruby>東京<rt>とうきょう</rt></ruby>"))
        #expect(!ruby.contains("［＃"), "a note is hidden")
    }

    @Test("a chapter is written once for its layout, and again when its rules or 繁簡 change")
    func writtenOncePerLayout() async throws {
        let rules = RuleBox()
        let adapter = TXTBrowserLayoutResourceAdapter(chapters: try Self.chapters("simplified"), rules: { rules.value })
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

    @Test("an offset in the engine's text and in the same text with a line break after the heading and each paragraph")
    func linedOffsets() {
        let text = TXTEngineChapterText(titleText: "題", paragraphs: TXTChapterHTML.paragraphs(of: "一二\n三\n\n四五六\n"))
        #expect(text.text == "題一二三四五六")
        #expect(text.lined == "題\n一二\n三\n四五六\n")
        // Where a paragraph ends and the next starts, a start is the next one's, an end the one before's.
        let starts = [(0, 0), (1, 2), (2, 3), (3, 5), (4, 7), (5, 8), (6, 9), (7, 10)]
        for (engine, lined) in starts {
            #expect(text.linedOffset(forEngineOffset: engine, side: .start) == lined, "start \(engine)")
        }
        let ends = [(1, 1), (2, 3), (3, 4), (4, 6), (7, 10)]
        for (engine, lined) in ends {
            #expect(text.linedOffset(forEngineOffset: engine, side: .end) == lined, "end \(engine)")
        }
        let back = [(0, 0), (1, 1), (2, 1), (3, 2), (4, 3), (5, 3), (6, 4), (7, 4), (8, 5), (9, 6), (10, 7)]
        for (lined, engine) in back {
            #expect(text.engineOffset(forLinedOffset: lined) == engine, "lined \(lined)")
        }

        // A line that held only a note is an empty paragraph: a start passes it.
        let noted = TXTEngineChapterText(titleText: "", paragraphs: TXTChapterHTML.paragraphs(of: "一\n［＃改ページ］\n二\n"))
        #expect(noted.text == "一二")
        #expect(noted.lined == "一\n\n二\n")
        #expect(noted.linedOffset(forEngineOffset: 1, side: .start) == 3)
        #expect(noted.linedOffset(forEngineOffset: 1, side: .end) == 1)
        #expect(noted.engineOffset(forLinedOffset: 2) == 1)

        // A chapter of a heading alone.
        let bare = TXTEngineChapterText(titleText: "題", paragraphs: [])
        #expect(bare.linedOffset(forEngineOffset: 1, side: .start) == 1)
        #expect(bare.engineOffset(forLinedOffset: 2) == 1)
    }

    @Test("a line of 改ページ, 改丁 or 改見開き starts the paragraph after it on a new page; other notes start none")
    func pageBreakLines() async throws {
        let paragraphs = TXTChapterHTML.paragraphs(of: "一\n［＃改ページ］\n［＃ここから２字下げ］\n二\n［＃改段］\n三\n［＃改丁］\n")
        #expect(paragraphs.map { TXTChapterHTML.bodyText([$0]) } == ["一", "", "", "二", "", "三", ""])
        let breaks = paragraphs.map { paragraph -> Bool in
            guard paragraph.count == 1, case .pageBreak = paragraph[0] else { return false }
            return true
        }
        #expect(breaks == [false, true, false, false, false, false, true])
        #expect(TXTChapterHTML.html(titleHTML: "", paragraphs: paragraphs) ==
            "<html><body><p>一</p><p></p><p></p><p class=\"yd-page-break\">二</p><p></p><p>三</p><p></p></body></html>")
        #expect(AozoraMarkupParser.isPageBreakLine("［＃改見開き］"))
        #expect(!AozoraMarkupParser.isPageBreakLine("文字［＃改ページ］"), "a line with text is no page break")
        // Read in runs between the breaks, a block opened before one reads after it as across 改段.
        let spanning = TXTChapterHTML.paragraphs(of: "［＃ここから２字下げ］\n一《いち》\n［＃改ページ］\n｜二《に》\n［＃ここで字下げ終わり］\n")
        let across = TXTChapterHTML.paragraphs(of: "［＃ここから２字下げ］\n一《いち》\n［＃改段］\n｜二《に》\n［＃ここで字下げ終わり］\n")
        #expect(spanning.map { String(describing: $0) } == across.enumerated().map {
            String(describing: $0.offset == 2 ? [RenderableNode.pageBreak] : $0.element)
        })
        let crlf = TXTChapterHTML.paragraphs(of: "一\r\n［＃改ページ］\r\n二\r\n")
        #expect(TXTChapterHTML.html(titleHTML: "", paragraphs: crlf).contains("<p class=\"yd-page-break\">二</p>"))

        // Laid out, a page starts there, also when the paragraph is a 對話氣泡, under every title
        // style and in vertical writing.
        let text = "第一章 換頁\n換頁之前。\n［＃改ページ］\n［＃ここから２字下げ］\n「換頁之後。」他說。\n［＃改段］\n最後一段。\n"
        let chapters = TXTBookChapters(text: text, chapterIndexes: TXTChapterParser.parseChapterIndexes(text, bookTitle: "書名"))
        for variant in [Variant.plain, .bubbles, .vertical, .hidden, .template, .design, .designBubbles] {
            let adapter = TXTBrowserLayoutResourceAdapter(chapters: chapters, rules: { [] })
            let engine = await engine(adapter, settings: Self.settings(variant))
            defer { engine.cancelPendingWork() }
            _ = await engine.preloadChapter(at: 0)
            let laidOut = try #require(engine.chapterText(forSpine: 0)) as NSString
            let page = { (words: String) in engine.pageIndex(forSpine: 0, charOffset: laidOut.range(of: words).location) }
            #expect(page("換頁之後") == page("換頁之前") + 1, "\(variant)")
            #expect(page("最後一段") == page("換頁之後"), "\(variant): 改段 starts no page")
        }
    }

    // MARK: - The book

    @Test("the reader's renderer lays the book out with the browser engine, its text for search and AI from the file")
    func loadedOnTheBrowserEngine() async throws {
        let chapters = try Self.chapters("aozora")
        let renderer = EPUBPageRenderer()
        var laidOut: [Int] = []
        renderer.loadTXT(chapters: chapters, bookIdentifier: UUID().uuidString,
                         renderSize: CGSize(width: 300, height: 400), settings: Self.settings(),
                         movesLegacyText: { spine, _ in laidOut.append(spine) })
        let engine = try #require(renderer.engine as? BrowserLayoutPageEngine)
        defer { engine.cancelPendingWork() }
        #expect(renderer.loadedTXTChapters != nil)
        for await ready in renderer.$isCoreTextReady.values where ready { break }
        let outcome = await engine.preloadChapter(at: 0)
        #expect(engine.choice(for: 0)?.isBrowser == true, "\(outcome)")
        // Each chapter laid out is handed over to move the places the legacy engine saved in it.
        #expect(laidOut.contains(0))
        let text = try #require(await renderer.localChapterText(at: 0).text)
        #expect(text.contains("私は東京へ行った。") && !text.contains("［＃") && !text.contains("《"))
    }

    // MARK: - Places the legacy engine saved

    @Test("an engine of its own gives a chapter's text and legacy string, the reader's engine untouched")
    func legacyChapterApart() async throws {
        let chapters = try Self.chapters("basic")
        // The store's rules, as the reader's own adapter reads them.
        let adapter = TXTBrowserLayoutResourceAdapter(chapters: chapters)
        let engine = await engine(adapter, settings: Self.settings())
        defer { engine.cancelPendingWork() }
        let text = try #require(engine.chapterText(forSpine: 0))

        let renderer = EPUBPageRenderer()
        let apart = try #require(await renderer.legacyTXTChapter(
            chapters: chapters, renderSize: CGSize(width: 300, height: 400),
            settings: Self.settings(), spine: 0))
        #expect(apart.engineText == text)
        #expect(apart.legacy.text == (try adapter.legacyText(forChapter: 0, engineText: text))?.text)
        #expect(renderer.engine == nil, "nothing published")
    }

    @Test("a saved place moves to the same words in the engine's text before the reader restores it")
    func savedPlaceMoves() async throws {
        let chapters = try Self.chapters("basic")
        let folder = try LegacyOnlinePositionTests.Folder()
        let bookId = UUID().uuidString
        let legacy = try #require(Self.goldens.first { $0.document == "basic" && $0.chapter == 0 && $0.variant == .plain })
            .expected
        let saved = (legacy as NSString).range(of: "中間").location
        await folder.store.save(CoreTextReadingPosition(spineIndex: 0, charOffset: saved), for: bookId)

        let renderer = EPUBPageRenderer()
        let moved = await LegacyPosition.convertSavedPosition(bookId: bookId, positions: folder.store) { spine in
            await renderer.legacyTXTChapter(chapters: chapters, renderSize: CGSize(width: 300, height: 400),
                                            settings: Self.settings(), spine: spine)?.legacy
        }
        #expect(moved)
        let place = try #require(folder.store.loadSync(for: bookId))
        let apart = try #require(await renderer.legacyTXTChapter(
            chapters: chapters, renderSize: CGSize(width: 300, height: 400),
            settings: Self.settings(), spine: 0))
        #expect(place.charOffset == (apart.engineText as NSString).range(of: "中間").location)
        #expect(place.charOffset != saved)
        #expect(folder.store.offsetSpace(for: bookId) == OffsetSpace.browserText)
    }
}

private final class RuleBox: @unchecked Sendable {
    var value: [ReplaceRule] = []
}
