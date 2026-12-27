import Foundation
import YueduCoreText
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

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

    /// The class of a comment card's block, a source's (`OnlineChapterHTML`) or a module's
    /// (`BrowserAddedPicture.cardMarkup`), and of a source's `FULL` picture that opens nothing.
    static let cardClass = "yd-card-block"

    /// Added to `cardClass` for a comment on the paragraph just above it (a 熱評).
    static let attachedCardClass = "yd-card-attached"

    /// 段距 under a card, which the engine adds only after lines of text. Over it, the 段距 the
    /// paragraph above ends with; none for a comment on that paragraph, which hangs from its last
    /// line as 起點 draws it: the card's tail touches the line, so the text and its comment read
    /// as one.
    private static func cardCSS(for settings: ReaderRenderSettings) -> String {
        let spacing = number(max(0, settings.paragraphSpacing))
        return ".\(cardClass) { margin-block-start: 0 !important; margin-block-end: \(spacing)px !important; }\n"
            + ".\(cardClass).\(attachedCardClass) { margin-block-start: -\(spacing)px !important; }"
    }

    /// What the class naming a picture in a paragraph's text starts with (`OnlineChapterHTML`).
    static let pictureInTextClass = "yd-picture-in-text"

    /// Legado sets a picture in the text's line when both its sides are shorter than this, and
    /// any other on a line of its own (`TextChapterLayout`: `imgSize.width < 80 && imgSize.height < 80`).
    static let illustrationMinimumPixels: CGFloat = 80

    /// `input` with each picture in the text that is an illustration by its size on a block of
    /// its own, centred, 段距 under it (the text before it brings its own): left in the line, one
    /// as wide as the column wrapped, and the text before it was justified across the column as
    /// no paragraph's last line is. In the user sheet, so the source's rules win. Nil when there
    /// is none. `pictures`: `BrowserLayoutResourceProviding.picturesInText`.
    static func settingIllustrations(_ pictures: [String: String], in input: CSSFrontendInput,
                                     settings: ReaderRenderSettings,
                                     image: (String) -> PlatformImage?) -> CSSFrontendInput? {
        let names = pictures.compactMap { name, source -> String? in
            guard let image = image(source) else { return nil }
            #if canImport(UIKit)
            let scale = image.scale
            #else
            let scale: CGFloat = 1
            #endif
            return max(image.size.width, image.size.height) * scale >= illustrationMinimumPixels ? name : nil
        }.sorted()
        guard !names.isEmpty else { return nil }
        let spacing = number(max(0, settings.paragraphSpacing))
        let css = names.map { name in
            """
            .\(name) { display: block; }
            img.\(name) { margin-inline: auto; margin-block-start: 0; margin-block-end: \(spacing)px; max-width: 100%; }
            """
        }
        return CSSFrontendInput(html: input.html, stylesheets: input.stylesheets, diagnostics: input.diagnostics,
                                userStylesheet: ([input.userStylesheet].compactMap { $0 } + css).joined(separator: "\n"))
    }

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
        html { text-indent: \(number(settings.firstLineIndentEm))em; }
        body { margin: 0; }
        p { margin-block-start: 0; margin-block-end: 0; }
        .\(standalone) { text-align: center; text-indent: 0; }
        img.\(standalone), svg.\(standalone) { display: block; margin-left: auto; margin-right: auto; }
        """
    }

    /// `input` with the reader's sheet after every sheet of the book's, 段距 around the comment
    /// cards it holds, and for a chapter of the reader's own its defaults as the user sheet.
    static func applying(to input: CSSFrontendInput, settings: ReaderRenderSettings,
                         readerChapters: Bool = false) -> CSSFrontendInput {
        let userStylesheet = readerChapters ? defaultsCSS(for: settings) : input.userStylesheet
        var stylesheets = input.stylesheets
        let sheets = [
            css(for: settings, readerChapters: readerChapters),
            input.html.containsMarker(cardClass) ? cardCSS(for: settings) : nil,
        ].compactMap { $0 }
        if !sheets.isEmpty {
            let css = sheets.joined(separator: "\n")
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

    /// Locale-independent, so a decimal comma never reaches the CSS.
    static func number(_ value: CGFloat) -> String {
        String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), Double(value))
    }
}
