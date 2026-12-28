import Foundation
import SwiftSoup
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
    /// no paragraph's last line is. In the user sheet, so the source's rules win; one they size for
    /// the text (`sizedForText`) stays in its line. Nil when there is none.
    /// `pictures`: `BrowserLayoutResourceProviding.picturesInText`.
    static func settingIllustrations(_ pictures: [String: String], in input: CSSFrontendInput,
                                     settings: ReaderRenderSettings,
                                     image: (String) -> PlatformImage?) -> CSSFrontendInput? {
        var names = pictures.compactMap { name, source -> String? in
            guard let image = image(source) else { return nil }
            return max(image.size.width, image.size.height) * image.scale >= illustrationMinimumPixels ? name : nil
        }.sorted()
        guard !names.isEmpty else { return nil }
        let inLine = sizedForText(names, in: input)
        names.removeAll(where: inLine.contains)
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

    /// The pictures of `names` that the source's stylesheets size for a line of text or place
    /// themselves, as `OnlineChapterHTML.isSizedOrPlaced` reads their attributes: an emoji is often
    /// a large file its class draws at 1em.
    private static func sizedForText(_ names: [String], in input: CSSFrontendInput) -> Set<String> {
        let sheets = input.activeAuthorStylesheets.filter { $0.source != .inline(nodeOrdinal: readerSheetOrdinal) }
        let rules = sheets.flatMap { CSSParser.parse(css: $0.text) }.filter { rule in
            !placementProperties.isDisjoint(with: rule.declarationOrder)
        }
        // Most sources only fit pictures to the column (`max-width: 100%`): no need to match those.
        guard rules.contains(where: { rule in
            rule.declarations.contains(where: setsInText) || rule.importantDeclarations.contains(where: setsInText)
        }) else { return [] }
        let document: Document, pictures: [Element]
        do {
            document = try SwiftSoup.parse(input.html)
            pictures = try document.select("img").array()
        } catch {
            AppLogger.parse("Illustrations: the chapter could not be read", context: ["error": String(describing: error)])
            return []
        }
        // An element does not keep its parents, which the selectors ask about.
        return withExtendedLifetime(document) { Set(names.filter { name in
            guard let picture = pictures.first(where: { $0.hasClass(name) }) else { return false }
            let matching = rules.enumerated()
                .filter { $0.element.selector.matches(element: picture, parent: picture.parent()) }
                .sorted { ($0.element.specificity, $0.offset) < ($1.element.specificity, $1.offset) }
                .map(\.element)
            var used: [String: String] = [:]
            for rule in matching { used.merge(rule.declarations) { $1 } }
            for rule in matching { used.merge(rule.importantDeclarations) { $1 } }
            return used.contains(where: setsInText)
        }) }
    }

    private static let placementProperties: Set<String> = [
        "width", "height", "max-width", "max-height", "display", "float", "position",
    ]

    /// Whether a declaration keeps a picture in its line, or takes it out of the flow.
    private static func setsInText(_ property: String, _ value: String) -> Bool {
        let value = value.lowercased()
        switch property {
        case "width", "height", "max-width", "max-height":
            // An em is the text's own size at any reading size, so it counts as CSS's 16px.
            let pixels: CGFloat? = switch CSSLengthResolver.parse(value) {
            case .px(let length): length
            case .pt(let length): length * 96 / 72
            case .em(let length), .rem(let length): length * 16
            default: nil
            }
            return pixels.map { $0 < illustrationMinimumPixels } ?? false
        case "display": return value.hasPrefix("inline")
        case "float": return value == "left" || value == "right"
        case "position": return value == "absolute" || value == "fixed"
        default: return false
        }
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
                                     nodeOrdinal: readerSheetOrdinal))
        }
        guard stylesheets.count != input.stylesheets.count || userStylesheet != input.userStylesheet else { return input }
        return CSSFrontendInput(html: input.html, stylesheets: stylesheets, diagnostics: input.diagnostics,
                                userStylesheet: userStylesheet)
    }

    /// Where the reader's own sheet stands among the document's: after them all.
    private static let readerSheetOrdinal = Int.max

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
