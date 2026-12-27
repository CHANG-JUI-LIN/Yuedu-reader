import Foundation
import SwiftSoup
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreText

/// A module's comments in a chapter the browser engine lays out (a reflowable EPUB's): the
/// chapter's HTML with a badge at the end of each commented paragraph and a card under it or
/// after the chapter.
///
/// It stands between the engine and the book's own resource: every reader of a chapter's HTML
/// sees the same additions, and the pictures they name are served beside the book's. The
/// additions are `<img>` elements the package gives no character of the source text
/// (`BrowserAddedContent`), so a position, a bookmark or a highlight is where it was whether
/// the comments have arrived or not.
@MainActor
final class BrowserChapterAdditions: BrowserLayoutResourceProviding {
    typealias Picture = BrowserAddedPicture

    private let base: any BrowserLayoutResourceProviding
    weak var source: (any ReaderChapterDecorationSource)?
    /// The settings the chapter is laid out with now: a picture is drawn at the reading size,
    /// in the theme's text colour.
    var settings: () -> ReaderRenderSettings? = { nil }
    private var pictures: [Int: [String: Picture]] = [:]

    init(base: any BrowserLayoutResourceProviding, source: (any ReaderChapterDecorationSource)?) {
        self.base = base
        self.source = source
    }

    // MARK: - The book's own

    var chapterCount: Int { base.chapterCount }
    var declaredLanguage: String? { base.declaredLanguage }
    var preparesChapterText: Bool { base.preparesChapterText }
    var honorsPageBreaks: Bool { base.honorsPageBreaks }
    /// A comment adds no character to the chapter's source: its size is the book's.
    var progressBasis: BookReadingProgress.Basis { base.progressBasis }
    func chapterDataSize(at index: Int) async -> Int { await base.chapterDataSize(at: index) }
    /// A comment's bubble is drawn in the theme's text colour.
    func drawsInThemeColors(forChapter index: Int) -> Bool {
        pictures[index]?.isEmpty == false || base.drawsInThemeColors(forChapter: index)
    }
    func picturesInText(forChapter index: Int) -> [String: String] { base.picturesInText(forChapter: index) }
    func chapterTitle(at index: Int) -> String { base.chapterTitle(at: index) }
    func chapterSourceHref(at index: Int) -> String? { base.chapterSourceHref(at: index) }
    func resolveMediaAttachment(forChapter index: Int, media: EPUBMediaAttachment) -> EPUBMediaAttachment {
        base.resolveMediaAttachment(forChapter: index, media: media)
    }
    func cssFrontendInput(forChapter index: Int, html: String) async -> CSSFrontendInput {
        await base.cssFrontendInput(forChapter: index, html: html)
    }
    func prepareFonts(requests: Set<BrowserFontRequest>) async { await base.prepareFonts(requests: requests) }
    func fontResolver() -> BrowserFontResolver? { base.fontResolver() }

    // MARK: - With the comments

    func chapterHTML(at index: Int) async throws -> String {
        let html = try await base.chapterHTML(at: index)
        // A chapter whose source drew comments of its own is left as it is: a second bubble on
        // a paragraph helps nobody (`ReaderChapterDecorations.hasSourceComments`).
        guard let source, !Self.hasSourceComments(html) else {
            pictures[index] = nil
            return html
        }
        let title = base.chapterTitle(at: index)
        guard let added = Self.inject(into: html, spine: index, placements: { paragraphs in
            source.placements(forSpine: index, title: title, paragraphs: paragraphs)
        }) else {
            pictures[index] = nil
            return html
        }
        pictures[index] = added.pictures
        return added.html
    }

    func prefetchImages(forChapter index: Int, html: String, renderWidth: CGFloat) async -> [String: PlatformImage] {
        var images = await base.prefetchImages(forChapter: index, html: html, renderWidth: renderWidth)
        for (name, picture) in pictures[index] ?? [:] where html.contains(name) {
            images[name] = await image(of: picture, forChapter: index, renderWidth: renderWidth)
        }
        return images
    }

    func loadImage(forChapter index: Int, source: String, renderWidth: CGFloat) async -> PlatformImage? {
        if let picture = pictures[index]?[source] { return await image(of: picture, forChapter: index, renderWidth: renderWidth) }
        return await base.loadImage(forChapter: index, source: source, renderWidth: renderWidth)
    }

    // MARK: - Pictures

    private func image(of picture: Picture, forChapter index: Int, renderWidth: CGFloat) async -> PlatformImage? {
        guard let settings = settings() else { return nil }
        return await picture.image(settings: settings, renderWidth: renderWidth) { [base] source in
            await base.loadImage(forChapter: index, source: source, renderWidth: renderWidth)
        }
    }

    /// Whether `html` has a 段評 of its source's (`ReaderHTMLUtilities.reviewURLScheme`).
    static func hasSourceComments(_ html: String) -> Bool {
        html.containsMarker("\(ReaderHTMLUtilities.reviewURLScheme)://", ignoringCase: true)
    }

    // MARK: - Injection

    /// Elements that hold a paragraph of the chapter when no other of them is inside.
    private static let blocks = "p, div, li, blockquote, h1, h2, h3, h4, h5, h6, dd, dt"

    /// `html` with the comments `placements` gives for its paragraphs' text, and the pictures the
    /// added elements name. Nil when there is nothing to add.
    ///
    /// The document is parsed as the package parses it (`SwiftSoup.parse`) and written back
    /// without reformatting, so the package reads the same text nodes it would read from `html`:
    /// the chapter's source text is the same with and without the additions
    /// (`BrowserChapterAdditionsTests`).
    static func inject(into html: String, spine: Int,
                       placements: ([String]) -> ReaderCommentPlacements?) -> (html: String, pictures: [String: Picture])? {
        do {
            let document = try SwiftSoup.parse(html)
            guard let body = document.body() else { return nil }
            let paragraphs = try body.select(blocks).array().filter { try $0.select(blocks).size() == 1 }
            let texts = paragraphs.map(text(of:))
            guard let placements = placements(texts), !placements.isEmpty else { return nil }
            document.outputSettings().prettyPrint(pretty: false)

            var pictures: [String: Picture] = [:]
            var cardCount = 0
            func card(_ card: ReaderCommentPlacements.Card, attached: Bool = false) -> String {
                cardCount += 1
                let name = "\(Picture.scheme):card/\(spine)/\(cardCount)"
                pictures[name] = .card(card.content)
                return Picture.cardMarkup(name: name, href: card.href, attached: attached)
            }
            for (position, bubble) in placements.bubbles where paragraphs.indices.contains(position) {
                let count = String(bubble.count)
                let name = Picture.bubbleName(count: count, traits: bubble.traits)
                pictures[name] = .bubble(count: count, traits: bubble.traits)
                try paragraphs[position].append(Picture.bubbleMarkup(name: name, href: bubble.href))
            }
            for (position, cards) in placements.cards where paragraphs.indices.contains(position) {
                // The first hangs from the paragraph, the others follow it.
                try paragraphs[position].after(cards.enumerated().map { card($1, attached: $0 == 0) }.joined())
            }
            if !placements.chapterEnd.isEmpty {
                try body.append(placements.chapterEnd.map { card($0) }.joined())
            }
            return (try document.outerHtml(), pictures)
        } catch {
            AppLogger.render("chapter comments: the chapter's HTML could not be read; it is laid out without them",
                             context: ["spine": spine, "error": String(describing: error)])
            return nil
        }
    }

    /// A paragraph's own text: without a ruby's reading, which no site's quote of the paragraph has.
    private static func text(of element: Element) -> String {
        var text = ""
        func walk(_ node: Node) {
            if let node = node as? TextNode {
                text += node.getWholeText()
            } else if let element = node as? Element, !["rt", "rp"].contains(element.tagName().lowercased()) {
                element.getChildNodes().forEach(walk)
            }
        }
        walk(element)
        return text
    }
}
