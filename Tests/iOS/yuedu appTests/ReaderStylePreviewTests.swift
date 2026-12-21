import Testing
import UIKit
import YueduCoreText
@testable import yuedu_app

/// The settings pages' previews (`ReaderStylePreview`): the reader's own layout of a few lines.
@Suite("Reader style previews")
@MainActor
struct ReaderStylePreviewTests {
    @Test("a title laid out as a chapter's heading, nothing when the style hides it")
    func titleShowsUnlessHidden() async throws {
        var style = ChapterTitleStyle.default
        let shown = try await ReaderStylePreview.layout(title: "第一章 初入江湖", text: "",
                                                         settings: settings(title: style), width: 320)
        #expect(!shown.isEmpty)
        #expect(shown.height > 0)
        #expect(text(of: shown).contains("初入江湖"))

        style.visible = false
        let hidden = try await ReaderStylePreview.layout(title: "第一章 初入江湖", text: "",
                                                          settings: settings(title: style), width: 320)
        #expect(hidden.isEmpty)
    }

    @Test("speech becomes bubbles the page's painter draws, the view tall enough for their ink")
    func dialogueLinesBecomeBubbles() async throws {
        var base = settings(title: .default)
        base.dialogueBubbleStyle = ReaderDialogueBubbleStyle(isEnabled: true)
        let preview = try await ReaderStylePreview.layout(
            title: nil, text: "「你今天怎麼這麼早？」\n「睡不著，就先過來了。」", settings: base, width: 320)
        let bubbles = preview.displayList.items.filter {
            guard case .fill(let fill) = $0 else { return false }
            return fill.hostDecoration?.value is ReaderDialogueBubblePaint
        }
        #expect(bubbles.count == 2)
        #expect(preview.drawnHeight >= preview.height)
    }

    @Test("the column is as tall as its lines")
    func heightFollowsTheLines() async throws {
        let one = try await ReaderStylePreview.layout(title: nil, text: "一行", settings: settings(title: .default),
                                                       width: 320)
        let three = try await ReaderStylePreview.layout(title: nil, text: "一行\n二行\n三行",
                                                         settings: settings(title: .default), width: 320)
        #expect(three.height > one.height * 2)
    }

    @Test("九宮格's preview frames both quotes of its sample as the page lays them out")
    func framePreviewDecoratesBothQuotes() async throws {
        let model = RegexHighlightRuleEditorModel(rule: .custom(name: "Frame", pattern: "x")) { _ in }
        model.lightStyle.decoration.backgroundColorHex = 0xFFE1C7
        let configuration = try model.framePreviewConfiguration(appearance: .light)
        let text = RegexHighlightRuleEditorModel.framePreviewText
        let preview = try await ReaderStylePreview.layout(
            title: nil, text: text,
            settings: RegexHighlightRuleEditorModel.previewSettings(
                configuration: configuration, appearance: .light, textColor: .black,
                backgroundColor: .white, displayScale: 1),
            width: 240)

        var decorated = ""
        for case .text(let item) in preview.displayList.items {
            let attributed = item.attributedText
            attributed.enumerateAttribute(RegexHighlightDecoration.attributeKey,
                                          in: NSRange(location: 0, length: attributed.length)) { value, range, _ in
                if value is RegexHighlightDecoration { decorated += attributed.attributedSubstring(from: range).string }
            }
        }
        let expression = try NSRegularExpression(pattern: RegexHighlightRuleEditorModel.framePreviewPattern)
        let quotes = expression.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
            .map { (text as NSString).substring(with: $0.range) }
        #expect(quotes.count == 2)
        let squeezed = { (s: String) in s.filter { !$0.isWhitespace } }
        #expect(squeezed(decorated) == squeezed(quotes.joined()))
    }

    private func settings(title: ChapterTitleStyle) -> ReaderRenderSettings {
        ReaderRenderSettings(
            theme: "preview-test", textColor: .black, backgroundColor: .white, fontSize: 17,
            lineHeightMultiple: 1.2, lineSpacing: 0, paragraphSpacing: 8, letterSpacing: 0,
            marginH: 0, marginV: 0, footerHeight: 0, contentInsets: .zero, chapterTitleStyle: title)
    }

    private func text(of preview: ReaderStylePreview) -> String {
        preview.displayList.items.compactMap { item -> String? in
            guard case .text(let text) = item else { return nil }
            return text.text
        }.joined()
    }
}
