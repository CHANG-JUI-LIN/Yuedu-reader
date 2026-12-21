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

    /// The class a chapter's text stage gives a block that holds a picture and nothing else, and
    /// a picture standing in the body itself (`OnlineChapterHTML`): the defaults centre it there,
    /// as the legacy builder centred an image-only block (`centerStandaloneImages`) and Legado
    /// centres a picture on its own line. Every rule of the source still wins.
    static let standalonePictureClass = "yd-standalone-image"

    /// The reader's defaults for a chapter of its own, as the user sheet
    /// (`CSSFrontendInput.userStylesheet`, the CSS user origin), so every rule of the source's
    /// wins, even a `*` rule (「所有样式都要遵守书源」): the legacy engine's defaults for one. 段首縮排 on the root, inherited by every
    /// paragraph the source does not indent itself; a `<p>` with no margins, so only the reader's
    /// 段距 separates paragraphs, where the engine's own defaults add WebKit's 1em; a body with
    /// none of WebKit's 8px around the text; and a picture on its own centred and not indented
    /// (`standalonePictureClass`).
    static func defaultsCSS(for settings: ReaderRenderSettings) -> String {
        let standalone = standalonePictureClass
        return """
        html { text-indent: \(firstLineIndent(for: settings)); }
        body { margin: 0; }
        p { margin-block-start: 0; margin-block-end: 0; }
        .\(standalone) { text-align: center; text-indent: 0; }
        img.\(standalone), svg.\(standalone) { display: block; margin-left: auto; margin-right: auto; }
        """
    }

    /// `input` with the reader's sheet after every sheet of the book's, and for a chapter of
    /// the reader's own its defaults as the user sheet.
    static func applying(to input: CSSFrontendInput, settings: ReaderRenderSettings,
                         readerChapters: Bool = false) -> CSSFrontendInput {
        let userStylesheet = readerChapters ? defaultsCSS(for: settings) : input.userStylesheet
        var stylesheets = input.stylesheets
        if let css = css(for: settings, readerChapters: readerChapters) {
            let lastOrder = stylesheets.map(\.sourceOrder).max() ?? -1
            let lastCompatibilityOrder = stylesheets.compactMap(\.currentCompatibilityOrder).max() ?? -1
            stylesheets.append(sheet(css, order: lastOrder + 1, compatibilityOrder: lastCompatibilityOrder + 1,
                                     nodeOrdinal: Int.max))
        }
        guard stylesheets.count != input.stylesheets.count || userStylesheet != input.userStylesheet else { return input }
        return CSSFrontendInput(html: input.html, stylesheets: stylesheets, diagnostics: input.diagnostics,
                                userStylesheet: userStylesheet)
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

    /// 段首縮排 as a `text-indent` value: N characters. Every character advances its font size
    /// plus 字距 (`BrowserLayoutConfig.letterSpacing`, applied to each character as kerning), so
    /// N em alone leaves the first line off the grid of the lines below it (FB-354); the sum
    /// adds the spacing of N characters, and its em term still follows each paragraph's size.
    static func firstLineIndent(for settings: ReaderRenderSettings) -> String {
        let indent = settings.firstLineIndentEm
        let spacing = indent * settings.letterSpacing
        guard spacing != 0 else { return "\(number(indent))em" }
        return "calc(\(number(indent))em + \(number(spacing))px)"
    }

    /// Locale-independent, so a decimal comma never reaches the CSS.
    static func number(_ value: CGFloat) -> String {
        String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), Double(value))
    }
}
