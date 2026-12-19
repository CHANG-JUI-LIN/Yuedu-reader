import Foundation
import YueduCoreText

/// The reader's own author sheet for the EPUB engine that cascades CSS, after every sheet of
/// the book's: 套用書本間距 (`ReaderBookSpacingStyleSheet`) and 章節標題樣式
/// (`ReaderChapterTitleStyleSheet`). Every layout path asks `BrowserLayoutPageEngine` for its
/// style input, so the admission scan and the layout read the same sheets.
enum ReaderStyleSheet {
    /// Nil while the book's own styling is left alone.
    static func css(for settings: ReaderRenderSettings) -> String? {
        let parts = [
            ReaderBookSpacingStyleSheet.css(for: settings),
            ReaderChapterTitleStyleSheet.css(for: settings),
        ].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    /// `input` with the reader's sheet after every sheet of the book's.
    static func applying(to input: CSSFrontendInput, settings: ReaderRenderSettings) -> CSSFrontendInput {
        guard let css = css(for: settings) else { return input }
        let lastOrder = input.stylesheets.map(\.sourceOrder).max() ?? -1
        let lastCompatibilityOrder = input.stylesheets.compactMap(\.currentCompatibilityOrder).max() ?? -1
        let sheet = AuthorStylesheet(
            source: .inline(nodeOrdinal: Int.max),
            text: css,
            sourceOrder: lastOrder + 1,
            currentCompatibilityOrder: lastCompatibilityOrder + 1,
            currentCompatibilityOnly: false,
            media: nil,
            isAlternate: false
        )
        return CSSFrontendInput(html: input.html, stylesheets: input.stylesheets + [sheet],
                                diagnostics: input.diagnostics)
    }

    /// Locale-independent, so a decimal comma never reaches the CSS.
    static func number(_ value: CGFloat) -> String {
        String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), Double(value))
    }
}
