import Foundation
import SwiftSoup
import YueduCoreText

/// An online chapter's cached HTML as the browser engine reads it: the reader's chapter title,
/// the whitespace a paragraph starts with gone, 繁簡 and 替換規則 written into its text, and each
/// 段評 an added picture. What the legacy builder did to its attributed string
/// (`OnlineProviderAttributedStringBuilder`), done to the document, so the package lays out
/// the result like any chapter (PLAN 3-0, 3-4).
///
/// The chapter's text is then what a position, a bookmark or a highlight counts in:
/// - The title is the chapter's, typeset as a heading the reader styles; the source's own
///   copy of it, its first paragraph or heading when its text is the title's, gives way to it,
///   keeping its pictures (a title's 段評).
/// - A 段評 takes no character (`BrowserAddedContent`): positions are the same with the
///   reviews shown or not, arrived or not.
/// - 繁簡 and the rules change the text before the package reads it; the package converts
///   nothing again (`BrowserLayoutResourceProviding.preparesChapterText`).
enum OnlineChapterHTML {
    /// The class `ReaderHTMLUtilities.rewriteReviewComments` gives a 段評 count marker.
    static let reviewClass = "yd-review"

    /// The class `ReaderHTMLUtilities` gives a 段評 the source draws as a picture of its own
    /// (a Legado click-config image, an image with its own handler).
    static let reviewImageClass = "yd-review-image"

    /// What `prepared` makes of a chapter: the HTML the package reads, and the pictures its
    /// added elements name (`BrowserAddedPicture`).
    struct Prepared: Equatable, Sendable {
        let html: String
        let pictures: [String: BrowserAddedPicture]
        /// The pictures standing in a paragraph's text, each one's source by the class that names
        /// it: an illustration once its size is known (`ReaderStyleSheet.settingIllustrations`).
        var picturesInText: [String: String] = [:]
    }

    /// `body` with `title`, `conversion` and `rules` applied, as the HTML the package reads.
    /// Throws when the HTML cannot be read, as the package would on the same HTML.
    /// `bubbleWidthEm`: 氣泡大小, the width of a 段評 bubble in ems, written into the chapter.
    /// `titleArt`: the title's 進階樣式, nil for the plain title (`ChapterTitleArt.resolve`).
    nonisolated static func prepared(
        _ body: ChapterRenderBody, title: String, conversion: TextConversion, rules: [ReplaceRule],
        bubbleWidthEm: CGFloat = BrowserAddedPicture.bubbleWidthEm, titleArt: ChapterTitleArt? = nil
    ) throws -> Prepared {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let html: String
        switch body {
        case .html(let raw):
            // Cached chapters were rewritten when they were fetched; one cached before the
            // rewrite still carries `<comment>` (the legacy builder rewrites it here too).
            html = ReaderHTMLUtilities.rewriteReviewComments(raw)
        case .plainText(let text):
            html = ReaderHTMLUtilities.normalizedChapterHTML(
                title: "", paragraphs: ReaderHTMLUtilities.bodyParagraphs(
                    fromPlainText: text, excludingLeadingTitle: trimmedTitle))
        }
        let document = try SwiftSoup.parse(html)
        document.outputSettings().prettyPrint(pretty: false)
        guard let root = document.body() else { return Prepared(html: html, pictures: [:]) }

        let heading = try placeTitle(trimmedTitle, art: titleArt, in: root, document: document)
        try stripLeadingWhitespace(under: root)
        if conversion != .original { convert(under: root, to: conversion) }
        if !rules.isEmpty {
            let placeholders = try markReviewPictures(under: root)
            for rule in rules { try apply(rule, under: root, skipping: heading) }
            for placeholder in placeholders where placeholder.parent() != nil { try placeholder.remove() }
        }
        var pictures = try addReviewPictures(under: root, bubbleWidthEm: bubbleWidthEm)
        if heading != nil, titleArt == .design {
            pictures[BrowserAddedPicture.chapterTitleName] = .chapterTitle(trimmedTitle)
        }
        try markStandalonePictures(under: root)
        let picturesInText = try markPicturesInText(under: root)
        if !picturesInText.isEmpty {
            let styles = SourceStyleRules(try document.select("style").array().map { try $0.html() },
                                          properties: ["display", "white-space"])
            try keepSpacesBesidePictures(under: root, marked: Set(picturesInText.keys), styles: styles)
        }
        return Prepared(html: try document.outerHtml(), pictures: pictures, picturesInText: picturesInText)
    }

    // MARK: - Pictures on their own

    /// The class of a block that holds a picture and nothing else, and of a picture standing in
    /// the body itself (`ReaderStyleSheet.standalonePictureClass`).
    static let standalonePictureClass = ReaderStyleSheet.standalonePictureClass

    /// The blocks the legacy builder laid out as an image-only block (`renderBlock`): a
    /// paragraph, a sectioning element, a heading, a blockquote. A list item and a table cell
    /// it laid out otherwise.
    private static let pictureHolderTags: Set<String> = [
        "address", "article", "aside", "blockquote", "div", "figcaption", "figure", "footer", "h1", "h2", "h3",
        "h4", "h5", "h6", "header", "main", "nav", "p", "section",
    ]

    /// Marks each picture of the chapter's own that stands alone: the only thing its block holds
    /// besides blank text and line breaks, through a link or an inline element holding it alone
    /// (the legacy `singleImagePayload`), its block marked; or standing in the body, itself
    /// marked. Other pictures and 段評 cards beside it leave its block one of pictures only, which
    /// has no first line to indent. A 段評, an added picture and a picture whose source gave it a style are placed already.
    private static func markStandalonePictures(under root: Element) throws {
        // An `<svg>` is one picture to the legacy builder (its `.image(svgContent:)`), as to the package.
        for image in try root.select("img, svg").array() {
            guard !image.hasAttr(BrowserAddedContent.attributeName), !image.hasAttr("data-yd-imgstyle"),
                  reviewAnchor(around: image) == nil else { continue }
            var held: Element = image
            while let parent = held.parent() {
                let tag = parent.tagName().lowercased()
                if parent === root || tag == "body" {
                    try image.addClass(standalonePictureClass)
                    break
                }
                guard try holdsOnly(held, parent) else { break }
                if pictureHolderTags.contains(tag) {
                    try parent.addClass(standalonePictureClass)
                    break
                }
                guard !blockTags.contains(tag) else { break }
                held = parent
            }
        }
    }

    /// Names each picture of the chapter's own that shares its paragraph with text by a class of
    /// its own, on the picture and the inline elements around it, and returns their sources. One
    /// whose source gave it a style or a small size, or that stands in a heading, stays in its
    /// line; so does one in an inline element that holds only part of the paragraph's text.
    private static func markPicturesInText(under root: Element) throws -> [String: String] {
        var sources: [String: String] = [:]
        for image in try root.select("img").array() {
            let source = try image.attr("src")
            guard !source.isEmpty, !image.hasAttr(BrowserAddedContent.attributeName),
                  !image.hasAttr("data-yd-imgstyle"), !image.hasClass(standalonePictureClass),
                  try !isSizedOrPlaced(image), reviewAnchor(around: image) == nil,
                  let wrappers = try inlineWrappers(around: image) else { continue }
            let name = "\(ReaderStyleSheet.pictureInTextClass)-\(sources.count)"
            sources[name] = source
            for element in [image] + wrappers { try element.addClass(name) }
        }
        return sources
    }

    /// The inline elements from `image` up to its paragraph, when making each a block moves no
    /// other text off its line. Nil when it would, or the paragraph is a heading or holds only
    /// the picture (`markStandalonePictures`).
    private static func inlineWrappers(around image: Element) throws -> [Element]? {
        var wrappers: [Element] = []
        var held = image
        var sharesText = false
        while let parent = held.parent() {
            let alone = try holdsOnly(held, parent)
            // `held` has text of its own beside the picture, and there is more text beside it.
            if sharesText, !alone { return nil }
            if !alone { sharesText = true }
            let tag = parent.tagName().lowercased()
            if blockTags.contains(tag) { return sharesText && !headingTags.contains(tag) ? wrappers : nil }
            guard plainInlineTags.contains(tag) else { return nil }
            wrappers.append(parent)
            held = parent
        }
        return nil
    }

    /// Moves each space the package counts only while the pictures beside it stand in their line:
    /// blank text that starts a line is no text, and a picture on a block of its own starts one
    /// after it. Whether a picture is on one is known once it has loaded, so left there the space
    /// put every later place in the chapter one character off between a layout with the picture and
    /// one without it (`BrowserLayoutPageEngine.chapterSource`). It joins the text after it, in
    /// the same place; when that starts with a space or is past a picture, it goes after what the
    /// line holds before the picture, the picture then one character later; with neither, it is dropped.
    /// Where the source keeps its white space (`<pre>`) none is moved, and what is hidden is no text.
    private static func keepSpacesBesidePictures(under root: Element, marked: Set<String>,
                                                 styles: SourceStyleRules) throws {
        /// Blank text to move, the last of its paragraph before it that stays in a line, and the
        /// text after it.
        var moves: [(blank: TextNode, before: Node?, after: TextNode?)] = []
        /// Moves still looking for the text after them.
        var waiting: [Int] = []
        // Whether the line has content yet, with every picture in its line and with each on a block.
        var lineHasContent = false, blockHasContent = false
        var lastInLine: Node?

        func startParagraph() {
            (lineHasContent, blockHasContent, lastInLine) = (false, false, nil)
            waiting = []
        }
        func visit(_ node: Node, whiteSpace: String) throws {
            if let text = node as? TextNode {
                let characters = text.getWholeText()
                guard let first = characters.unicodeScalars.first else { return }
                // A line break the source keeps is text like any other.
                let keepsBreak = whiteSpace.hasPrefix("pre") && characters.contains(where: \.isNewline)
                guard characters.unicodeScalars.allSatisfy(isCollapsibleSpace), !keepsBreak else {
                    // One space only: two would be read as one.
                    if let move = waiting.first, !isCollapsibleSpace(first) { moves[move].after = text }
                    waiting = []
                    (lineHasContent, blockHasContent, lastInLine) = (true, true, text)
                    return
                }
                guard lineHasContent, !blockHasContent, !["pre", "pre-wrap"].contains(whiteSpace) else { return }
                waiting.append(moves.count)
                moves.append((text, lastInLine, nil))
                return
            }
            guard let element = node as? Element else { return }
            let tag = element.tagName().lowercased()
            let declared = try styles.declared(on: element)
            guard declared["display"] != "none", !element.hasAttr("hidden") else { return }
            let isBlock = blockTags.contains(tag)
            let isMarked = try element.classNames().contains(where: marked.contains)
            if isBlock { startParagraph() }
            if isMarked { blockHasContent = false }
            // A ruby is one piece: a space in its base would move its reading.
            if ["img", "svg", "br", "ruby"].contains(tag) {
                if tag != "br" { waiting = [] }
                lineHasContent = true
                if !isMarked { (blockHasContent, lastInLine) = (true, element) }
            } else {
                let inner = declared["white-space"] ?? (tag == "pre" ? "pre" : whiteSpace)
                for child in element.getChildNodes() { try visit(child, whiteSpace: inner) }
                if isMarked { blockHasContent = false }
            }
            if isBlock { startParagraph() }
        }
        try visit(root, whiteSpace: "normal")

        for move in moves {
            try move.blank.remove()
            if let after = move.after {
                after.text(" " + after.getWholeText())
            } else if let before = move.before {
                // The comment keeps it a text of its own: joined, two spaces would be read as one.
                try before.after(TextNode(" ", ""))
                try before.after(Comment(Array(" ".utf8), []))
            }
        }
    }

    /// CSS's collapsible white space, what the package takes for blank: no U+00A0, no U+3000.
    private static func isCollapsibleSpace(_ scalar: Unicode.Scalar) -> Bool {
        [" ", "\t", "\n", "\r", "\u{0C}"].contains(scalar)
    }

    /// True for a picture its source sizes for a line of text, or styles itself.
    private static func isSizedOrPlaced(_ image: Element) throws -> Bool {
        for side in ["width", "height"] {
            let value = try image.attr(side).trimmingCharacters(in: .whitespaces).lowercased()
            let digits = value.hasSuffix("px") ? String(value.dropLast(2)) : value
            if let size = Double(digits), size < Double(ReaderStyleSheet.illustrationMinimumPixels) { return true }
        }
        // Read as the stylesheets are: `max-width: 100%` fits a picture to the column, and one left in
        // its line for it took the first-line indent and ran off the page's edge.
        let own = CSSParser.parseDeclarationBlock(try image.attr("style"))
        return own.normal.merging(own.important) { $1 }.contains { property, value in
            ["display", "float", "position"].contains(property)
                || ReaderStyleSheet.setsInText(property, value.lowercased())
        }
    }

    /// True when `parent` shows `element` and no text: its other children are blank or invisible
    /// text, empty inline elements, line breaks, comments, other pictures of the chapter's own
    /// and cards.
    private static func holdsOnly(_ element: Element, _ parent: Element) throws -> Bool {
        try parent.getChildNodes().allSatisfy { node in
            if node === element { return true }
            if let other = node as? Element {
                switch other.tagName().lowercased() {
                case "br": return true
                case "img", "svg":
                    return try !other.hasAttr(BrowserAddedContent.attributeName)
                        && ["", "full"].contains(other.attr("data-yd-imgstyle").lowercased())
                default: return try showsNothing(other) || isCard(other)
                }
            }
            return showsNothing(node)
        }
    }

    /// Inline elements that show only what is in them.
    private static let plainInlineTags: Set<String> = [
        "a", "b", "em", "font", "i", "s", "small", "span", "strong", "sub", "sup", "u",
    ]

    /// True for blank text, zero-width characters, comments, and inline elements holding only those.
    private static func showsNothing(_ node: Node) -> Bool {
        if let text = node as? TextNode {
            return text.getWholeText().unicodeScalars.allSatisfy {
                $0.properties.isWhitespace || $0.properties.isDefaultIgnorableCodePoint
            }
        }
        guard let element = node as? Element else { return true }
        return plainInlineTags.contains(element.tagName().lowercased())
            && element.getChildNodes().allSatisfy(showsNothing)
    }

    // MARK: - 段評

    /// Each 段評 an added picture: a count marker the reader's own bubble with its count, a
    /// source's `style:"text"` picture drawn at the text's size (by the reader's bubble settings
    /// when it is a bubble the reader recognises), a source's card at its own size on a block of
    /// its own. None takes a character, so a position is the same with the reviews shown or
    /// not (`BrowserAddedContent`). What each opens stays its link.
    private static func addReviewPictures(under root: Element, bubbleWidthEm: CGFloat) throws -> [String: BrowserAddedPicture] {
        var pictures: [String: BrowserAddedPicture] = [:]
        // The legacy builder drew a count marker for any 段評 link but a picture's
        // (`HTMLStyledASTRenderableNodeConverter`, `.commentBadge`), its count the link's.
        for anchor in try root.select("a.\(reviewClass)").array() where !anchor.hasClass(reviewImageClass) {
            let href = try anchor.attr("href")
            guard let marker = ReaderHTMLUtilities.decodeReviewHref(href) else { continue }
            let name = BrowserAddedPicture.bubbleName(count: marker.count, traits: .plain)
            pictures[name] = .bubble(count: marker.count, traits: .plain)
            try anchor.before(BrowserAddedPicture.bubbleMarkup(name: name, href: href, widthEm: bubbleWidthEm))
            try anchor.remove()
        }
        for anchor in try root.select("a.\(reviewImageClass)").array() {
            // A FULL card is a block of its own (the legacy builder's `yd-review-full`), centred
            // at the size the image loader draws it to (`OnlineImageLoader`, `ReviewCardRaster`).
            let isCard = try isCard(anchor)
            if isCard {
                try anchor.addClass(ReaderStyleSheet.cardClass)
                if try commentsOnParagraphAbove(anchor, root: root) {
                    try anchor.addClass(ReaderStyleSheet.attachedCardClass)
                }
                try anchor.attr("style", "display:block;text-indent:0")
                try makeInlineWrappersBlocks(around: anchor)
            }
            for image in try anchor.select("img").array() {
                try image.attr(BrowserAddedContent.attributeName, "")
                if isCard {
                    try image.attr("style", blockPictureStyle)
                } else {
                    try drawAsText(image, bubbleWidthEm: bubbleWidthEm, into: &pictures)
                }
            }
        }
        // A `style:"text"` picture that opens nothing (its click configuration was not
        // understood) is the chapter's own and keeps its character, drawn as the others.
        for image in try root.select("img").array() where !image.hasAttr(BrowserAddedContent.attributeName) {
            let style = try image.attr("data-yd-imgstyle").lowercased()
            if try style == "full" || (style.isEmpty && drawsCard(image)) {
                // A picture that opens nothing and is `style:"FULL"`, or is a card by what it
                // draws (起點's 作家說): on a line of its own whatever its paragraph holds and
                // however that is indented, as Legado sets it.
                try image.attr("data-yd-imgstyle", "full")
                try image.addClass(ReaderStyleSheet.cardClass)
                if try commentsOnParagraphAbove(image, root: root) {
                    try image.addClass(ReaderStyleSheet.attachedCardClass)
                }
                try image.attr("style", blockPictureStyle)
                try makeInlineWrappersBlocks(around: image)
            } else if !style.isEmpty {
                try drawAsText(image, bubbleWidthEm: bubbleWidthEm, into: &pictures)
            }
        }
        return pictures
    }

    /// True for a card that is a comment on the text right above it: a 熱評, or a card the reader
    /// cannot read that its source wrote into the paragraph itself. 本章說 and 作者說 are the
    /// chapter's, wherever their source put them.
    private static func commentsOnParagraphAbove(_ card: Element, root: Element) throws -> Bool {
        let kind = try card.select("img").first().flatMap { image -> ReaderCommentCardKind? in
            guard let svg = CommentBubbleSVGRecognizer.svgString(src: try image.attr("src"), svgContent: nil) else { return nil }
            return ReviewCardContent.extract(from: svg)?.kind
        }
        guard kind == nil || kind == .hotComment else { return false }
        var node: Node = card
        while true {
            var previous = node.previousSibling()
            while let sibling = previous, showsNothing(sibling) { previous = sibling.previousSibling() }
            if let previous { return try endsInText(previous) }
            guard let parent = node.parent() as? Element, parent !== root else { return false }
            // Leaving its paragraph: only a card known to be a 熱評 belongs to the one before.
            if kind == nil, blockTags.contains(parent.tagName().lowercased()) { return false }
            node = parent
        }
    }

    /// True when the last thing `node` shows is text or a 段評 bubble in it: a paragraph's last
    /// line, not a title, a card or a picture.
    private static func endsInText(_ node: Node) throws -> Bool {
        guard let element = node as? Element else { return !showsNothing(node) }
        if headingTags.contains(element.tagName().lowercased()) || element.hasClass(ReaderStyleSheet.cardClass) { return false }
        if element.tagName().lowercased() == "img" { return element.hasAttr(BrowserAddedContent.attributeName) }
        guard let last = element.getChildNodes().last(where: { !showsNothing($0) }) else { return false }
        return try endsInText(last)
    }

    /// A picture on a block of its own, centred, no wider than the column.
    private static let blockPictureStyle = "display:block;margin:0 auto;max-width:100%"

    /// Makes each inline element around a card, up to its paragraph, a block: the package sets a
    /// block inside an inline element in the text's line, where the first-line indent pushes a
    /// card as wide as the column off the page. A card in an element its source hides stays hidden.
    private static func makeInlineWrappersBlocks(around card: Element) throws {
        var wrappers: [Element] = []
        var parent = card.parent()
        while let wrapper = parent, !blockTags.contains(wrapper.tagName().lowercased()) {
            if try hides(wrapper) { return }
            wrappers.append(wrapper)
            parent = wrapper.parent()
        }
        for wrapper in wrappers {
            let style = try wrapper.attr("style").trimmingCharacters(in: .whitespacesAndNewlines)
            let separator = style.isEmpty || style.hasSuffix(";") ? "" : ";"
            try wrapper.attr("style", style + separator + "display:block")
        }
    }

    /// True for an element with `hidden`, or `display: none` in its own style.
    private static func hides(_ element: Element) throws -> Bool {
        if element.hasAttr("hidden") { return true }
        return try element.attr("style").lowercased().filter { !$0.isWhitespace }.contains("display:none")
    }

    /// True for an SVG that reads as a review card, whichever way its source wrote it: the same
    /// readings `ReviewCardRaster` draws one by. A card behind a web address is not known here.
    private static func drawsCard(_ image: Element) throws -> Bool {
        let source = try image.attr("src")
        guard source.hasPrefix("data:image/svg"),
              CommentBubbleSVGRecognizer.recognize(src: source, svgContent: nil) == nil,
              let svg = CommentBubbleSVGRecognizer.svgString(src: source, svgContent: nil) else { return false }
        return ReviewCardContent.extract(from: svg) != nil || ReviewCardSVGMetrics.textCard(in: svg) != nil
    }

    /// True for a 段評 the source draws as a card: marked `FULL`, or given no style and no bubble
    /// the reader recognises. Legado sets every picture but a `TEXT` one on a line of its own
    /// (`TextChapterLayout.setTypeImage`); left in the text, a card as wide as the column is
    /// pushed off the page by the first-line indent.
    private static func isCard(_ element: Element) throws -> Bool {
        guard element.hasClass(reviewImageClass) else { return false }
        if try element.attr("data-yd-review-style").lowercased() == "full" { return true }
        let images = try element.select("img").array()
        return try !images.isEmpty && images.allSatisfy { image in
            try !image.hasAttr("data-yd-imgstyle")
                && CommentBubbleSVGRecognizer.recognize(src: image.attr("src"), svgContent: nil) == nil
        }
    }

    /// A Legado `style:"text"` picture (`data-yd-imgstyle`) as the legacy builder drew one: as
    /// wide as a character of the text, 1.5556 times that for `"TEXT"`, centred on the line; a
    /// bubble the reader recognises in the reader's own style at 氣泡大小
    /// (`NodeAttributedStringRenderer`, text-sized images). Any other picture is left as it is.
    private static func drawAsText(_ image: Element, bubbleWidthEm: CGFloat,
                                   into pictures: inout [String: BrowserAddedPicture]) throws {
        let style = try image.attr("data-yd-imgstyle")
        guard style.lowercased() == "text" else { return }
        let source = try image.attr("src")
        let recognized = CommentBubbleSVGRecognizer.recognize(src: source, svgContent: nil) != nil
        let widthEm = (recognized ? bubbleWidthEm : 1) * (style == "TEXT" ? BrowserAddedPicture.wideFactor : 1)
        let name = BrowserAddedPicture.sourceBubbleName(source: source, widthEm: widthEm)
        pictures[name] = .sourceBubble(source: source, widthEm: widthEm)
        try image.attr("src", name)
        try image.attr("style", "width:\(BrowserAddedPicture.em(widthEm))em")
    }

    /// A character for each 段評 picture while the rules read the chapter, as the legacy string
    /// held U+FFFC for it: a rule that covers it whole removes it, `$` sees it before the
    /// paragraph's end. Removed again once the rules have run.
    private static func markReviewPictures(under root: Element) throws -> [TextNode] {
        try root.select("a.\(reviewImageClass)").array().map { anchor in
            let placeholder = TextNode("\u{FFFC}", nil)
            try anchor.prependChild(placeholder)
            return placeholder
        }
    }

    // MARK: - Title

    /// Puts the chapter's title first, as a heading of `ReaderChapterTitleStyleSheet.titleClass`,
    /// and returns it; nil for
    /// a chapter with no title. The source's first paragraph or heading becomes it when its
    /// text is the title's (whitespace aside), its pictures kept after the title's text, as the
    /// legacy builder's `OnlineChapterTitleDeduplicator`; otherwise the heading goes before
    /// everything else.
    ///
    /// With a 進階樣式 template the title is the template, filled in (`templateClass`); with a
    /// design, the heading starts with the picture the design is drawn in (`artClass`).
    private static func placeTitle(_ title: String, art: ChapterTitleArt?, in root: Element,
                                   document: Document) throws -> Element? {
        guard !title.isEmpty else { return nil }
        let heading = try makeHeading(title, art: art, document: document)
        if let source = firstLeafBlock(in: root, depth: 0), titleKey(of: source) == titleKey(title) {
            for picture in pictures(of: source) { try heading.appendChild(picture) }
            try source.replaceWith(heading)
        } else {
            try root.prependChild(heading)
        }
        return heading
    }

    /// The reader's chapter title, as `prepared` places it, in HTML of its own: a TXT chapter,
    /// whose text is no HTML, starts with it (`TXTChapterHTML`). Empty for an empty title.
    /// `title` is the one shown: converted and trimmed.
    nonisolated static func titleHTML(_ title: String, art: ChapterTitleArt?) throws -> String {
        guard !title.isEmpty else { return "" }
        let document = Document.createShell("")
        document.outputSettings().prettyPrint(pretty: false)
        return try makeHeading(title, art: art, document: document).outerHtml()
    }

    private static func makeHeading(_ title: String, art: ChapterTitleArt?, document: Document) throws -> Element {
        typealias Sheet = ReaderChapterTitleStyleSheet
        let heading: Element
        if case .template(let template) = art {
            heading = try document.createElement("div").addClass(Sheet.templateClass)
            // In a block of its own, for the title's 段距 (`ReaderChapterTitleStyleSheet`).
            try heading.appendElement("div").html(ChapterTitleArt.filled(template, title: title))
        } else {
            heading = try document.createElement("h1").addClass(Sheet.titleClass)
            try writeTitle(title, into: heading, document: document)
            if art == .design {
                try heading.addClass(Sheet.designedClass)
                let picture = try document.createElement("img").addClass(Sheet.artClass)
                try picture.attr("src", BrowserAddedPicture.chapterTitleName)
                try picture.attr(BrowserAddedContent.attributeName, "")
                try heading.prependChild(picture)
            }
        }
        return heading
    }

    /// The title's text as the heading holds it: its number and its name marked as both when it
    /// has both.
    private static func writeTitle(_ title: String, into heading: Element, document: Document) throws {
        typealias Sheet = ReaderChapterTitleStyleSheet
        if let parts = splitTitle(title) {
            try heading.appendChild(try document.createElement("span").addClass(Sheet.numberClass).appendText(parts.number))
            if !parts.separator.isEmpty {
                try heading.appendChild(try document.createElement("span").addClass(Sheet.separatorClass)
                    .appendText(parts.separator))
            }
            try heading.appendChild(try document.createElement("span").addClass(Sheet.nameClass).appendText(parts.name))
        } else {
            try heading.appendText(title)
        }
    }

    // A title with a number and a name is marked up as both, whatever 拆分標題 says: the reader's
    // title sheet sets them on two lines when it is on (`ReaderChapterTitleStyleSheet.readerTitleCSS`)
    // and leaves out what stood between them, as the legacy engine did.

    /// `title` as `ChapterTitleSplitter` splits it, with what stands between the two; nil for a
    /// title with no number or no name.
    private static func splitTitle(_ title: String) -> (number: String, separator: String, name: String)? {
        let split = ChapterTitleSplitter.split(title)
        guard let number = split.number, !split.name.isEmpty, title.hasPrefix(number), title.hasSuffix(split.name) else {
            return nil
        }
        let whole = title as NSString
        let numberLength = (number as NSString).length, nameLength = (split.name as NSString).length
        guard numberLength + nameLength <= whole.length else { return nil }
        let separator = whole.substring(with: NSRange(location: numberLength, length: whole.length - numberLength - nameLength))
        return (number, separator, split.name)
    }

    /// Elements a chapter's text is in.
    private static let blockTags: Set<String> = [
        "address", "article", "aside", "blockquote", "body", "dd", "div", "dl", "dt", "figcaption", "figure",
        "footer", "h1", "h2", "h3", "h4", "h5", "h6", "header", "li", "main", "nav", "ol", "p", "pre",
        "section", "table", "td", "th", "tr", "ul",
    ]

    private static let headingTags: Set<String> = ["h1", "h2", "h3", "h4", "h5", "h6"]

    /// The first paragraph or heading of `element`, through the wrappers it starts with: nil
    /// when what comes first is text or anything else.
    private static func firstLeafBlock(in element: Element, depth: Int) -> Element? {
        guard depth < 12 else { return nil }
        for node in element.getChildNodes() {
            if let text = node as? TextNode {
                if text.getWholeText().allSatisfy(\.isWhitespace) { continue }
                return nil
            }
            guard let child = node as? Element else { continue }
            let tag = child.tagName().lowercased()
            if headingTags.contains(tag) { return child }
            guard ["p", "div", "section", "article", "main", "header"].contains(tag) else { return nil }
            let holdsBlocks = child.children().array().contains { blockTags.contains($0.tagName().lowercased()) }
            return holdsBlocks ? firstLeafBlock(in: child, depth: depth + 1) : child
        }
        return nil
    }

    private static func titleKey(_ text: String) -> String {
        String(text.filter { !$0.isWhitespace })
    }

    /// The text of `element` a reader sees as its words: no ruby reading, no 段評 count.
    private static func titleKey(of element: Element) -> String {
        var text = ""
        func walk(_ node: Node) {
            if let node = node as? TextNode {
                text += node.getWholeText()
            } else if let child = node as? Element {
                let tag = child.tagName().lowercased()
                guard tag != "rt", tag != "rp", !child.hasClass(reviewClass) else { return }
                child.getChildNodes().forEach(walk)
            }
        }
        walk(element)
        return titleKey(text)
    }

    /// What of a title's source element is not its text: its 段評, pictures and anything else
    /// with no words in it, in order, as the legacy builder kept a title's non-text runs.
    private static func pictures(of element: Element) -> [Element] {
        var kept: [Element] = []
        for node in element.getChildNodes() {
            guard let child = node as? Element else { continue }
            let tag = child.tagName().lowercased()
            if tag == "rt" || tag == "rp" { continue }
            if child.hasClass(reviewClass) || titleKey(of: child).isEmpty {
                kept.append(child)
            } else {
                kept += pictures(of: child)
            }
        }
        return kept
    }

    // MARK: - Leading whitespace

    /// Elements whose first text starts a line of their own.
    private static let lineStartingTags: Set<String> = [
        "address", "article", "aside", "blockquote", "body", "dd", "div", "dt", "figcaption", "footer",
        "h1", "h2", "h3", "h4", "h5", "h6", "header", "li", "main", "p", "section", "td", "th",
    ]

    /// Drops the whitespace each paragraph and each forced line starts with: the source's
    /// 「　　」 indent would stand before the reader's own (`text-indent`). The legacy builder
    /// trimmed every text node (`trimTextNodeBoundaries`) and its default rule 清除全形空格開頭
    /// removed the rest; whitespace inside a line stays, as the source's CSS says.
    private static func stripLeadingWhitespace(under root: Element) throws {
        for element in try root.getAllElements().array() where lineStartingTags.contains(element.tagName().lowercased()) {
            guard !isPreformatted(element) else { continue }
            for child in element.getChildNodes() where stripFirstText(of: child) { break }
        }
        for lineBreak in try root.select("br").array() where !isPreformatted(lineBreak) {
            var next = lineBreak.nextSibling()
            while let node = next, let text = node as? TextNode {
                if strip(text) { break }
                next = node.nextSibling()
            }
        }
    }

    /// Strips the first text of `node`, through inline elements; true once a line's first
    /// visible content is reached (text, a picture, a forced line, a block of its own).
    private static func stripFirstText(of node: Node) -> Bool {
        if let text = node as? TextNode { return strip(text) }
        guard let element = node as? Element else { return false }
        let tag = element.tagName().lowercased()
        if tag == "img" || tag == "br" || tag == "video" || tag == "audio" || tag == "iframe" { return true }
        if lineStartingTags.contains(tag) || element.hasClass(reviewClass) { return true }
        for child in element.getChildNodes() where stripFirstText(of: child) { return true }
        return false
    }

    /// Whitespace the reader takes for the start of a line: ASCII and Unicode spaces, the
    /// ideographic space, no-break spaces.
    private static func isLeadingBlank(_ character: Character) -> Bool {
        character.isWhitespace || character == "\u{3000}" || character == "\u{00A0}"
    }

    /// `text` without its leading blanks; true when something is left.
    private static func strip(_ text: TextNode) -> Bool {
        let whole = text.getWholeText()
        let kept = whole.drop(while: isLeadingBlank)
        if kept.count != whole.count { text.text(String(kept)) }
        return !kept.isEmpty
    }

    private static func isPreformatted(_ element: Element) -> Bool {
        var node: Element? = element
        while let current = node {
            if current.tagName().lowercased() == "pre" { return true }
            node = current.parent() as? Element
        }
        return false
    }

    // MARK: - 繁簡

    /// Converts each run of text as the package's own conversion would read it
    /// (`BrowserTextConversion.textRuns(under:)`), so a character takes its context across
    /// the inline elements it is joined with. The conversion keeps every character's UTF-16
    /// width (`TextConversion.apply`), so each node takes its own span back.
    private static func convert(under root: Element, to conversion: TextConversion) {
        for run in BrowserTextConversion.textRuns(under: root) {
            let texts = run.map { $0.getWholeText() }
            let joined = texts.joined()
            let converted = conversion.apply(to: joined) as NSString
            guard converted as String != joined else { continue }
            var location = 0
            for (node, text) in zip(run, texts) {
                let length = (text as NSString).length
                node.text(converted.substring(with: NSRange(location: location, length: length)))
                location += length
            }
        }
    }

    // MARK: - 替換規則

    /// A text node a rule reads, or a 段評, which a rule reads as one character.
    private struct Span {
        let node: Node
        let isReview: Bool
        let start: Int
        let length: Int
    }

    /// The chapter's text as a rule reads it, with the node each part of it comes from: each
    /// run of text (`BrowserTextConversion.textRuns(under:)`) with a line feed before and after
    /// it, as the legacy string had one around each paragraph; a 段評 as U+FFFC, the
    /// character the legacy string held for it; the title and runs of only whitespace left out.
    private static func ruleText(under root: Element, skipping heading: Element?) -> (text: String, spans: [Span]) {
        var text = "\n"
        var length = 1
        var spans: [Span] = []
        for run in BrowserTextConversion.textRuns(under: root) {
            guard let first = run.first, !isInside(first, heading) else { continue }
            var pieces: [(node: Node, isReview: Bool, text: String)] = []
            var reviews: [Element] = []
            for node in run {
                if let review = reviewAnchor(around: node) {
                    // One character for the 段評, however many text nodes its count has.
                    if !reviews.contains(where: { $0 === review }) {
                        reviews.append(review)
                        pieces.append((review, true, "\u{FFFC}"))
                    }
                } else {
                    pieces.append((node, false, node.getWholeText()))
                }
            }
            guard pieces.contains(where: { $0.isReview || !$0.text.allSatisfy(\.isWhitespace) }) else { continue }
            for piece in pieces {
                let units = (piece.text as NSString).length
                spans.append(Span(node: piece.node, isReview: piece.isReview, start: length, length: units))
                text += piece.text
                length += units
            }
            text += "\n"
            length += 1
        }
        return (text, spans)
    }

    /// One rule over the chapter's text, each of its edits written back into the nodes it
    /// covers: the replacement into the first, the rest of what it covers deleted, a 段評 it
    /// covers whole removed. A line feed between runs is no node's: deleting one joins nothing,
    /// inserting one splits nothing (accepted, PLAN 3-0). The text is read again for each rule,
    /// as each rule reads what the ones before it left.
    private static func apply(_ rule: ReplaceRule, under root: Element, skipping heading: Element?) throws {
        let (text, spans) = ruleText(under: root, skipping: heading)
        guard let edits = ReplaceRuleEngine.ruleEdits([rule], in: text, from: 0).first else { return }
        for edit in edits.reversed() { try write(edit, into: spans) }
    }

    private static func write(_ edit: ReplaceRuleEngine.Edit, into spans: [Span]) throws {
        let lower = edit.range.location, upper = NSMaxRange(edit.range)
        let covered = spans.filter { max($0.start, lower) < min($0.start + $0.length, upper) }
        // An insertion, or a match of only line feeds, goes into the text it touches.
        let target = covered.first { !$0.isReview }
            ?? spans.first { !$0.isReview && $0.start <= lower && lower <= $0.start + $0.length }
        for span in covered.reversed() {
            let from = max(lower, span.start) - span.start
            let to = min(upper, span.start + span.length) - span.start
            if span.isReview {
                if from == 0, to == span.length { try span.node.remove() }
                continue
            }
            guard let node = span.node as? TextNode else { continue }
            let replacement = span.node === target?.node ? edit.text : ""
            node.text((node.getWholeText() as NSString)
                .replacingCharacters(in: NSRange(location: from, length: to - from), with: replacement))
        }
        if let target, !covered.contains(where: { $0.node === target.node }), let node = target.node as? TextNode {
            let at = min(max(0, lower - target.start), target.length)
            node.text((node.getWholeText() as NSString)
                .replacingCharacters(in: NSRange(location: at, length: 0), with: edit.text))
        }
    }

    private static func reviewAnchor(around node: Node) -> Element? {
        var parent = node.parent()
        while let element = parent as? Element {
            if element.hasClass(reviewClass) || element.hasClass(reviewImageClass) { return element }
            if blockTags.contains(element.tagName().lowercased()) { return nil }
            parent = element.parent()
        }
        return nil
    }

    private static func isInside(_ node: Node, _ ancestor: Element?) -> Bool {
        guard let ancestor else { return false }
        var parent = node.parent()
        while let element = parent {
            if element === ancestor { return true }
            parent = element.parent()
        }
        return false
    }
}
