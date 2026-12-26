import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreText

/// A TXT chapter as the browser engine reads it (PLAN 4-2): the reader's chapter title, then
/// the chapter's paragraphs as the legacy builder split them (`TXTLazyAttributedStringBuilder`),
/// written as strings, never parsed: a chapter is up to 100 KB of text with nothing to read in it.
///
/// - The text comes with 繁簡 and the replace rules applied (`TXTBookChapters.text`), split by
///   `TXTChapterParser.paragraphsForChapterContent`, each paragraph trimmed.
/// - 青空文庫 markup is read as the legacy builder read it (`AozoraMarkupParser`): a note is
///   hidden, a ruby is a `<ruby>`, whose reading holds no text, as the legacy builder's did not.
/// - A paragraph keeps its white space as the file has it (`stylesheet`), as the legacy builder
///   kept it. So the engine's text of a chapter is the title's, then each paragraph's text one
///   after another (`bodyText`): what a re-split of the chapter index reads a place by
///   (`TXTReaderIndexMigrationService`), with no layout.
/// - A line that held only a note is an empty paragraph, which the engine lays out as nothing;
///   the legacy builder left a blank line there. A line of 改ページ, 改丁 or 改見開き
///   (`AozoraMarkupParser.isPageBreakLine`) is one too, and the paragraph after it starts a new
///   page (`pageBreakClass`), where the reader turns pages: the book asks for one there.
enum TXTChapterHTML {
    /// The class of a paragraph that starts a new page: the first with text after a line of
    /// 改ページ, 改丁 or 改見開き.
    static let pageBreakClass = "yd-page-break"

    /// The chapter's paragraphs, from its text: each one's text and rubies, and `[.pageBreak]`
    /// for a line of 改ページ, 改丁 or 改見開き. Each line is one paragraph, as it was before
    /// page breaks were read: the lines between them are read as one text each.
    nonisolated static func paragraphs(of text: String) -> [[RenderableNode]] {
        var paragraphs: [[RenderableNode]] = []
        var run = ""
        func readRun() {
            guard !run.isEmpty else { return }
            paragraphs += AozoraMarkupParser.parse(run).paragraphs
            run = ""
        }
        for line in TXTChapterParser.paragraphsForChapterContent(text) {
            let line = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if AozoraMarkupParser.isPageBreakLine(line) {
                readRun()
                paragraphs.append([.pageBreak])
            } else {
                run += line + "\n"
            }
        }
        readRun()
        return paragraphs
    }

    /// The chapter's HTML: `titleHTML` (`OnlineChapterHTML.titleHTML`, empty for no title), then
    /// a `<p>` for each paragraph, the first with text after a page break in `pageBreakClass`.
    nonisolated static func html(titleHTML: String, paragraphs: [[RenderableNode]]) -> String {
        var html = "<html><body>" + titleHTML
        html.reserveCapacity(paragraphs.reduce(html.utf8.count + 32) { $0 + $1.count * 16 })
        var breaksPage = false
        for paragraph in paragraphs {
            if isPageBreak(paragraph) {
                breaksPage = true
                html += "<p></p>"
                continue
            }
            if breaksPage, !paragraph.isEmpty {
                html += "<p class=\"\(pageBreakClass)\">"
                breaksPage = false
            } else {
                html += "<p>"
            }
            for node in paragraph { write(node, into: &html) }
            html += "</p>"
        }
        return html + "</body></html>"
    }

    private nonisolated static func isPageBreak(_ paragraph: [RenderableNode]) -> Bool {
        guard paragraph.count == 1, case .pageBreak = paragraph[0] else { return false }
        return true
    }

    /// What the engine's text holds of the chapter after its title: each paragraph's text,
    /// with nothing between them, a ruby's base without its reading, nothing for a page break.
    nonisolated static func bodyText(_ paragraphs: [[RenderableNode]]) -> String {
        var text = ""
        for paragraph in paragraphs {
            for node in paragraph { text += plainText(of: node) }
        }
        return text
    }

    /// Every paragraph's white space as the file has it, and a page before each paragraph a
    /// page break starts (`BrowserLayoutResourceProviding.honorsPageBreaks`); the reader's own
    /// styles set the rest.
    static let stylesheet = "p { white-space: pre-wrap; } p.\(pageBreakClass) { break-before: page; }"

    /// The heading a chapter titled `title` starts with, as the reader shows it (converted and
    /// trimmed, as the legacy builder showed it), and the 進階樣式 it is written with.
    @MainActor
    static func title(_ title: String, settings: ReaderRenderSettings?) async throws
        -> (html: String, art: ChapterTitleArt?) {
        let shown = title.converted(to: settings?.textConversion ?? .original)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let art = await ChapterTitleArt.drawn(forTitle: title, settings: settings)
        return (try OnlineChapterHTML.titleHTML(shown, art: art), art)
    }

    /// What the engine's text holds of a chapter's heading (`title`) under `settings`: the
    /// title's text, less what the reader's title sheet leaves out (a hidden title, the space
    /// 拆分標題 drops), or a template's text. Read from the engine's own tree of the heading
    /// alone, laid out to no page: a chapter's text is this, then its `bodyText`.
    @MainActor
    static func engineText(ofTitleHTML titleHTML: String, settings: ReaderRenderSettings) throws -> String {
        guard !titleHTML.isEmpty else { return "" }
        let input = ReaderStyleSheet.applying(
            to: .currentCompatibility(html: html(titleHTML: titleHTML, paragraphs: []), cssTexts: [stylesheet]),
            settings: settings, readerChapters: true)
        let config = BrowserLayoutConfig(renderWidth: 320, renderHeight: 480, rootFontSize: settings.fontSize,
                                         fontFamilies: [], textColor: .black, backgroundColor: .white)
        let session = BrowserLayoutSession(input: input, config: config, imageLoader: { _ in nil }, generation: 0)
        try session.prepare()
        return session.sourceText
    }

    private nonisolated static func write(_ node: RenderableNode, into html: inout String) {
        switch node {
        case .text(let text):
            html += ReaderHTMLUtilities.escapeHTML(text)
        case .ruby(let base, let reading, _):
            html += "<ruby>"
            for part in base { write(part, into: &html) }
            html += "<rt>" + ReaderHTMLUtilities.escapeHTML(reading) + "</rt></ruby>"
        case .pageBreak:
            // A paragraph of its own (`html`), never inside one.
            break
        default:
            // The 青空文庫 reader of TXT makes text and rubies only.
            AppLogger.render("TXT chapter paragraph holds a node it does not write",
                             context: ["node": String(describing: node).prefix(80).description])
        }
    }

    private nonisolated static func plainText(of node: RenderableNode) -> String {
        switch node {
        case .text(let text): text
        case .ruby(let base, _, _): base.map(plainText(of:)).joined()
        default: ""
        }
    }
}
