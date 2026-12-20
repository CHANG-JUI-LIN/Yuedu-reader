import Foundation
import YueduCoreText

/// The reader's own author sheet for the EPUB engine that cascades CSS, after every sheet of
/// the book's: 套用書本間距 (`ReaderBookSpacingStyleSheet`) and 章節標題樣式
/// (`ReaderChapterTitleStyleSheet`). Every layout path asks `BrowserLayoutPageEngine` for its
/// style input, so the admission scan and the layout read the same sheets.
enum ReaderStyleSheet {
    /// Nil while the book's own styling is left alone. `readerChapters`: the chapter's text and
    /// title are the reader's own (`BrowserLayoutResourceProviding.preparesChapterText`), as an
    /// online chapter's are: its source's styling always stands, as it did on the legacy
    /// engine, which never read 套用書本間距 for one, and the title is the reader's.
    static func css(for settings: ReaderRenderSettings, readerChapters: Bool = false) -> String? {
        if readerChapters { return ReaderChapterTitleStyleSheet.readerTitleCSS(for: settings) }
        let parts = [
            ReaderBookSpacingStyleSheet.css(for: settings),
            ReaderChapterTitleStyleSheet.css(for: settings),
        ].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    /// The reader's defaults for a chapter of its own, before every sheet of the chapter's, so
    /// what the source declares wins (「所有样式都要遵守书源」): the legacy engine's defaults for
    /// one (`HTMLAttributedStringBuilder.defaultStyles`). 段首縮排 on the root, inherited by
    /// every paragraph the source does not indent itself; a `<p>` with no margins, so only the
    /// reader's 段距 separates paragraphs, where the engine's own defaults add WebKit's 1em; and
    /// a body with none of WebKit's 8px around the text.
    static func defaultsCSS(for settings: ReaderRenderSettings) -> String {
        """
        html { text-indent: \(number(settings.firstLineIndentEm))em; }
        body { margin: 0; }
        p { margin-block-start: 0; margin-block-end: 0; }
        """
    }

    /// `input` with the reader's sheet after every sheet of the book's, and for a chapter of
    /// the reader's own its defaults before them.
    static func applying(to input: CSSFrontendInput, settings: ReaderRenderSettings,
                         readerChapters: Bool = false) -> CSSFrontendInput {
        var stylesheets = input.stylesheets
        if readerChapters {
            let firstOrder = stylesheets.map(\.sourceOrder).min() ?? 0
            let firstCompatibilityOrder = stylesheets.compactMap(\.currentCompatibilityOrder).min() ?? 0
            stylesheets.insert(sheet(defaultsCSS(for: settings), order: firstOrder - 1,
                                     compatibilityOrder: firstCompatibilityOrder - 1, nodeOrdinal: Int.min), at: 0)
        }
        if let css = css(for: settings, readerChapters: readerChapters) {
            let lastOrder = stylesheets.map(\.sourceOrder).max() ?? -1
            let lastCompatibilityOrder = stylesheets.compactMap(\.currentCompatibilityOrder).max() ?? -1
            stylesheets.append(sheet(css, order: lastOrder + 1, compatibilityOrder: lastCompatibilityOrder + 1,
                                     nodeOrdinal: Int.max))
        }
        guard stylesheets.count != input.stylesheets.count else { return input }
        return CSSFrontendInput(html: input.html, stylesheets: stylesheets, diagnostics: input.diagnostics)
    }

    private static func sheet(_ css: String, order: Int, compatibilityOrder: Int, nodeOrdinal: Int) -> AuthorStylesheet {
        AuthorStylesheet(
            source: .inline(nodeOrdinal: nodeOrdinal),
            text: css,
            sourceOrder: order,
            currentCompatibilityOrder: compatibilityOrder,
            currentCompatibilityOnly: false,
            media: nil,
            isAlternate: false
        )
    }

    /// Locale-independent, so a decimal comma never reaches the CSS.
    static func number(_ value: CGFloat) -> String {
        String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), Double(value))
    }
}
