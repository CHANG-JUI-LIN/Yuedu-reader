import Foundation
import SwiftSoup

enum ReaderHTMLUtilities {
    /// Strips markup from a source fragment and returns plain display text.
    ///
    /// By default all whitespace (including newlines) is collapsed to single
    /// spaces — correct for titles, where a single line is wanted and the result
    /// is reused as a matching/dedup key. Pass `preservingLineBreaks: true` for
    /// multi-line fields such as book intros/summaries, so the "\n" separators the
    /// source emits (and `<br>`/`</p>` boundaries) survive as paragraph breaks
    /// instead of flattening into one run-on block.
    static func displayText(fromHTMLFragment text: String, preservingLineBreaks: Bool = false) -> String {
        var result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { return "" }

        // Markup and entity handling is skipped for text that carries neither.
        //
        // Every step in this section is a no-op on plain text, but not a free one:
        // `Entities.unescape` walks the string in SwiftSoup, and each
        // `replacingOccurrences(options: .regularExpression)` bridges to NSString and
        // compiles a fresh NSRegularExpression. Chapter titles reach here already
        // sanitized (`BookStore.addOnlineBook` / `addWebBrowsedBook` clean them on
        // write), and `ReadingBook.latestChapterDisplayTitle` re-cleans one on every
        // bookshelf row body — which is what a library publish behind the open reader
        // paid for, per row. `&` and `<` are the only characters any step below can
        // act on, so one scan for each decides whether that step can do anything.
        if result.utf8.contains(UInt8(ascii: "&")) {
            // Book-source summaries frequently contain named/numeric HTML entities
            // beyond the small common set below (for example `&lrm;`). Decode them
            // before stripping markup so encoded tags are normalized as well.
            if let decoded = try? Entities.unescape(result) {
                result = decoded
            }

            result = result.replacingOccurrences(
                of: #"(?i)&lt;\s*br\s*/?\s*&gt;"#,
                with: "\n",
                options: .regularExpression
            )
        }

        // Re-checked rather than reusing the test above: unescaping turns `&lt;` into
        // a real `<`, so a fragment that arrived fully encoded only grows tags here.
        if result.utf8.contains(UInt8(ascii: "<")) {
            result = result.replacingOccurrences(
                of: #"(?i)<\s*br\s*/?\s*>"#,
                with: "\n",
                options: .regularExpression
            )
            result = result.replacingOccurrences(
                of: #"(?i)</(?:p|div|li|h[1-6]|section|article|blockquote|dt|dd|tr)>"#,
                with: "\n",
                options: .regularExpression
            )
            result = result.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        }

        let entities: [(String, String)] = [
            ("&nbsp;", " "),
            ("&#160;", " "),
            ("&ensp;", " "),
            ("&emsp;", " "),
            ("&thinsp;", ""),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&amp;", "&"),
            ("&quot;", "\""),
            ("&#34;", "\""),
            ("&apos;", "'"),
            ("&#39;", "'"),
        ]
        // Every entry above starts with `&`; without one, all twelve passes are
        // twelve full scans that cannot match.
        if result.utf8.contains(UInt8(ascii: "&")) {
            for (entity, replacement) in entities {
                result = result.replacingOccurrences(of: entity, with: replacement, options: .caseInsensitive)
            }
        }

        // Directional formatting controls are invisible layout hints, not book
        // description content. Keep joiners used by emoji/scripts, removing only
        // the bidi controls commonly emitted as HTML entities by source rules.
        let bidiControls: Set<UInt32> = [
            0x061C, 0x200E, 0x200F,
            0x202A, 0x202B, 0x202C, 0x202D, 0x202E,
            0x2066, 0x2067, 0x2068, 0x2069,
            0xFEFF,
        ]
        // Testing first keeps the common case at one scan instead of a scan plus a
        // whole new string; the filter allocates unconditionally even when it drops
        // nothing.
        if result.unicodeScalars.contains(where: { bidiControls.contains($0.value) }) {
            result = String(result.unicodeScalars.filter { !bidiControls.contains($0.value) })
        }

        if preservingLineBreaks {
            // Keep newlines as line breaks; only collapse horizontal whitespace and
            // trim spaces hugging each break, so intros retain paragraph structure.
            return result
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .replacingOccurrences(of: "\u{000B}", with: " ")
                .replacingOccurrences(of: "\u{000C}", with: " ")
                .replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
                .replacingOccurrences(of: #"[ \t]*\n[ \t]*"#, with: "\n", options: .regularExpression)
                .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return result
            .replacingOccurrences(of: #"[ \t\f\v\r\n]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func paragraphs(fromPlainText text: String) -> [String] {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\u{000B}", with: " ")
            .replacingOccurrences(of: #"[ \t\f]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !normalized.isEmpty else { return [] }

        let explicitParagraphs = normalized
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard explicitParagraphs.count <= 1,
              let onlyParagraph = explicitParagraphs.first,
              onlyParagraph.count >= 420 else {
            return explicitParagraphs
        }

        return sentenceChunks(from: onlyParagraph)
    }

    /// Wraps newline-separated segments in `<p>` when the HTML has no block-level structure.
    ///
    /// Online sources frequently deliver chapter bodies as plain-text paragraphs joined by "\n"
    /// or by `<br>`, with only *inline* markup mixed in (links, 段評 bubble `<img>`s). Handed
    /// straight to SwiftSoup, those breaks collapse to whitespace (or to a soft break inside one
    /// block) and the whole chapter renders as a single run-on paragraph. This restores paragraph
    /// breaks generically (not per-source): content that already carries its own block structure
    /// (`<p>`/`<div>`/…) is returned unchanged, except for literal source newlines inside a `<p>`,
    /// which are promoted to separate paragraphs.
    static func wrapNewlineParagraphsIfNeeded(_ html: String) -> String {
        let paragraphNormalized = splitNewlineSeparatedParagraphContents(in: html)
        guard !containsBlockLevelTag(paragraphNormalized) else { return paragraphNormalized }
        let segments = paragraphNormalized
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard segments.count > 1 else { return paragraphNormalized }
        return segments.map { "<p>\($0)</p>" }.joined(separator: "\n")
    }

    /// Source rules sometimes wrap an entire chapter in one `<p>` while retaining the original
    /// paragraphs as CR/LF text. HTML parsers correctly collapse those characters as whitespace,
    /// so turn them into real paragraph boundaries before parsing. Existing paragraph attributes
    /// are retained on every resulting paragraph.
    private static func splitNewlineSeparatedParagraphContents(in html: String) -> String {
        guard html.containsMarker("\n") || html.containsMarker("\r") else { return html }

        var result = ""
        var cursor = html.startIndex
        var didSplit = false

        while let openingPrefix = html.rangeOfMarker("<p", ignoringCase: true, from: cursor) {
            let afterP = openingPrefix.upperBound
            guard afterP == html.endIndex || html[afterP] == ">" || html[afterP].isWhitespace else {
                result += html[cursor..<afterP]
                cursor = afterP
                continue
            }
            guard let openingEnd = html[afterP...].firstIndex(of: ">"),
                  let closingRange = html.rangeOfMarker(
                    "</p>", ignoringCase: true, from: html.index(after: openingEnd)
                  )
            else {
                break
            }

            let innerStart = html.index(after: openingEnd)
            let inner = String(html[innerStart..<closingRange.lowerBound])
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            let segments = inner
                .components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            result += html[cursor..<openingPrefix.lowerBound]
            if segments.count > 1 {
                let openingTag = String(html[openingPrefix.lowerBound...openingEnd])
                result += segments
                    .map { "\(openingTag)\($0)</p>" }
                    .joined(separator: "\n")
                didSplit = true
            } else {
                result += html[openingPrefix.lowerBound..<closingRange.upperBound]
            }
            cursor = closingRange.upperBound
        }

        guard didSplit else { return html }
        result += html[cursor..<html.endIndex]
        return result
    }

    /// Rewrites `<br>`-separated prose into real paragraphs, scoped to the block that contains it.
    ///
    /// Sources hand the reader a chapter body whose paragraph separator is `<br>`
    /// (`段落一<br>段落二<br>…`). SwiftSoup keeps `<br>` as an inline break, so such a chapter reaches
    /// CoreText as a single paragraph: only its very first line receives `text-indent`, and every
    /// following paragraph sits flush against the margin with no paragraph spacing.
    ///
    /// Legado never hits this: `HtmlFormatter.format` rewrites `</?(?:div|p|br|hr|h\d|article|dd|dl)>`
    /// to "\n" and `ContentProcessor.getContent` then prefixes every non-empty line with
    /// `ReadBookConfig.paragraphIndent`, so its indent depends only on line breaks, never on markup.
    ///
    /// The scope rule is what makes this narrower than legado, and it is structural rather than
    /// statistical: `<br>` is promoted when it sits directly inside a **container** block
    /// (`<div>`, `<body>`, `<article>`, …), and left alone inside a **paragraph** block
    /// (`<p>`, `<h1>`–`<h6>`, `<li>`, `<dd>`, …). A container makes no claim about paragraphs, so a
    /// `<br>` in it is the source's paragraph separator; a `<p>` already declares "this is one
    /// paragraph", so a `<br>` in it is a genuine soft break (verse, address lines) and stays one.
    ///
    /// Real shapes this covers, all captured live on 2026-08-23:
    /// `<div id="nr1">…<br><br>…</div>` (笔迷读), `<h2>章节名</h2>…<br>…` (新笔趣阁 wap),
    /// `<p>站点公告</p><div>…<br>…</div>` (笔趣阁 biquluo), and bare `段落一<br>段落二` (书旗) where the
    /// container is `<body>` itself. Earlier this was gated on the *whole fragment* carrying no
    /// block tag, so any one of those stray elements silently cancelled promotion for the chapter.
    @discardableResult
    static func promoteBreakSeparatedParagraphs(in body: Element) -> Int {
        var promoted = 0
        for container in [body] + ((try? body.select("div, article, section, main, center, blockquote, td")
            .array()) ?? []) {
            promoted += promoteBreakSeparatedParagraphs(inContainer: container)
        }
        return promoted
    }

    /// Blocks that declare "I am one paragraph" — a `<br>` inside them is a soft break.
    private static let paragraphBlockTags: Set<String> = [
        "p", "h1", "h2", "h3", "h4", "h5", "h6", "li", "dd", "dt", "figcaption", "caption", "th"
    ]

    /// Blocks that only group content — they say nothing about paragraphs.
    private static let containerBlockTags: Set<String> = [
        "body", "div", "article", "section", "main", "center", "blockquote", "td", "html"
    ]

    private static func isBlockElement(_ element: Element) -> Bool {
        let tag = element.tagName().lowercased()
        return paragraphBlockTags.contains(tag)
            || containerBlockTags.contains(tag)
            || ["ul", "ol", "dl", "table", "thead", "tbody", "tfoot", "tr", "figure", "pre", "hr"]
                .contains(tag)
    }

    private static func promoteBreakSeparatedParagraphs(inContainer container: Element) -> Int {
        let children = container.getChildNodes()
        guard children.contains(where: { ($0 as? Element)?.tagName().lowercased() == "br" }) else {
            return 0
        }

        // Group the container's direct children into paragraph runs. A `<br>` closes the current
        // run; a nested block element (a heading, the source's notice `<p>`, a `<ul>`) is passed
        // through untouched and also closes the run around it.
        var groups: [[Node]] = [[]]
        var passthrough: [Int: Node] = [:]
        for node in children {
            if let element = node as? Element {
                let tag = element.tagName().lowercased()
                if tag == "br" {
                    groups.append([])
                    continue
                }
                if isBlockElement(element) {
                    groups.append([])
                    passthrough[groups.count - 1] = element
                    groups.append([])
                    continue
                }
            }
            groups[groups.count - 1].append(node)
        }

        // A source that separates paragraphs with `<br>` also uses literal "\n" for the same job in
        // the same chapter (SwiftSoup keeps those in the text node; only rendering would collapse
        // them). Once this container is known to be `<br>`-separated, both are the same separator.
        var paragraphs: [[Node]] = []
        var order: [(isPassthrough: Bool, index: Int)] = []
        for (groupIndex, group) in groups.enumerated() {
            if let block = passthrough[groupIndex] {
                order.append((true, paragraphs.count))
                paragraphs.append([block])
                continue
            }
            var current: [Node] = []
            func flush() {
                guard current.contains(where: { hasVisibleContent($0) }) else {
                    current.removeAll()
                    return
                }
                order.append((false, paragraphs.count))
                paragraphs.append(current)
                current.removeAll()
            }
            for node in group {
                guard let textNode = node as? TextNode else {
                    current.append(node)
                    continue
                }
                let pieces = textNode.getWholeText().components(separatedBy: "\n")
                for (pieceIndex, piece) in pieces.enumerated() {
                    if pieceIndex > 0 { flush() }
                    let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    current.append(TextNode(trimmed, ""))
                }
            }
            flush()
        }

        // Only rebuild when promotion actually produces more than one prose paragraph — a lone
        // trailing `<br>` must not restructure the chapter.
        let proseCount = order.filter { !$0.isPassthrough }.count
        guard proseCount > 1 else { return 0 }

        do {
            // Detach back-to-front before re-appending: SwiftSoup's `appendChild` reparents through
            // `parentNode.removeChild(child)`, which indexes `childNodes` by the child's cached
            // `siblingIndex`. Clearing the container first (`empty()`) leaves those indices dangling
            // and the reparent traps on an out-of-range `Array.remove(at:)`. Reverse order keeps
            // every remaining sibling index valid while the list drains.
            for node in children.reversed() { try node.remove() }
            for entry in order {
                let nodes = paragraphs[entry.index]
                if entry.isPassthrough {
                    for node in nodes { try container.appendChild(node) }
                    continue
                }
                let paragraph = Element(try Tag.valueOf("p"), "")
                for node in nodes { try paragraph.appendChild(node) }
                try container.appendChild(paragraph)
            }
        } catch {
            AppLogger.parse("⟐ brPromotion failed", context: ["error": String(describing: error)])
            return 0
        }
        return proseCount
    }

    /// Bounds how deeply `root`'s element tree nests, the way Blink caps its parser's DOM depth.
    ///
    /// HTML5 tree construction has no depth limit, and source markup that never closes an inline
    /// element nests one level deeper per paragraph: `第1段<font>…<br><font>…<br>…` puts paragraph
    /// N under N `<font>`s, and an unclosed `<div>` per paragraph does the same with blocks. Every
    /// stage after the parse then recurses once per level on a fixed-size thread stack: SwiftSoup's
    /// `outerHtmlFast` (Crashlytics 66f63f61 — `___chkstk_darwin` under `Element.html()` in the
    /// chapter fetcher, on a 512KB cooperative-pool thread), and at display time the reader's
    /// `HTMLStyledASTRenderableNodeConverter` and the AST walks around it on the main thread.
    /// Bounding the tree once, right after it is parsed, bounds all of them — they only ever see
    /// this tree or HTML serialized from it.
    ///
    /// An element at `maxDepth` whose subtree goes further is rebuilt flat, in document order:
    /// its own leaf content stays its own, and each descendant's run of leaf content (text, `<br>`,
    /// `<img>`, any element without element children) is wrapped in a shallow copy of that
    /// descendant — tag and attributes, no children. A `<div>`-per-paragraph chain therefore stays
    /// one block per paragraph, and a review anchor keeps its `<img>`. What is lost is only style
    /// inheritance between levels beyond `maxDepth`, which no real chapter reaches.
    ///
    /// Iterative throughout: a recursive walk here would overflow on exactly the input it exists
    /// for. Returns how many subtrees were flattened.
    @discardableResult
    static func limitNestingDepth(in root: Element, maxDepth: Int) throws -> Int {
        var flattened = 0
        var pending: [(element: Element, depth: Int)] = [(root, 0)]
        while let (element, depth) = pending.popLast() {
            let children = element.children().array()
            guard depth < maxDepth else {
                if children.contains(where: { hasElementChild($0) }) {
                    try flattenSubtree(of: element)
                    flattened += 1
                }
                continue
            }
            for child in children {
                pending.append((child, depth + 1))
            }
        }
        return flattened
    }

    private static func hasElementChild(_ node: Node) -> Bool {
        node.getChildNodes().contains { $0 is Element }
    }

    /// Detaches `element`'s children back-to-front (each removal keeps the remaining siblings'
    /// cached `siblingIndex` valid — see `promoteBreakSeparatedParagraphs(inContainer:)`) and
    /// returns them in document order, parentless, so re-appending them is O(1) apiece.
    private static func detachChildren(of element: Element) throws -> [Node] {
        let children = element.getChildNodes()
        for child in children.reversed() {
            try child.remove()
        }
        return children
    }

    private static func flattenSubtree(of container: Element) throws {
        var rebuilt: [Node] = []
        var run: [Node] = []
        let containerChildren = try detachChildren(of: container)
        var stack: [(owner: Element, children: [Node], next: Int)] = [(container, containerChildren, 0)]

        func flushRun(into owner: Element) throws {
            guard !run.isEmpty else { return }
            if owner === container {
                rebuilt.append(contentsOf: run)
            } else {
                let segment = owner.getAttributes().map {
                    Element(owner.tag(), owner.getBaseUri(), $0.clone())
                } ?? Element(owner.tag(), owner.getBaseUri())
                for node in run {
                    try segment.appendChild(node)
                }
                rebuilt.append(segment)
            }
            run.removeAll()
        }

        while let top = stack.indices.last {
            let frame = stack[top]
            guard frame.next < frame.children.count else {
                try flushRun(into: frame.owner)
                stack.removeLast()
                continue
            }
            let child = frame.children[frame.next]
            stack[top].next += 1
            if let element = child as? Element, hasElementChild(element) {
                try flushRun(into: frame.owner)
                let elementChildren = try detachChildren(of: element)
                stack.append((element, elementChildren, 0))
            } else {
                run.append(child)
            }
        }

        for node in rebuilt {
            try container.appendChild(node)
        }
    }

    private static func hasVisibleContent(_ node: Node) -> Bool {
        if let textNode = node as? TextNode {
            return !textNode.getWholeText().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if let element = node as? Element {
            let tag = element.tagName().lowercased()
            if ["img", "image", "svg", "video", "audio", "iframe"].contains(tag) { return true }
            let text = ((try? element.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return !text.isEmpty || !element.children().isEmpty()
        }
        return false
    }

    /// Tags that give a fragment paragraph structure of its own. `<br>` is deliberately absent —
    /// whether it separates paragraphs depends on the block it sits in, which is decided on the
    /// parsed tree by `promoteBreakSeparatedParagraphs(in:)`.
    private static func containsBlockContainerTag(_ html: String) -> Bool {
        let containerTags = [
            "<p", "<div", "<li", "<ul", "<ol", "<h1", "<h2", "<h3", "<h4", "<h5", "<h6",
            "<blockquote", "<section", "<article", "<table", "<figure", "<pre", "<dl", "<dd", "<dt",
            // A raw inline <svg> document may contain internal newlines — never split it into <p>.
            "<svg"
        ]
        return containerTags.contains { html.containsMarker($0, ignoringCase: true) }
    }

    private static func containsBlockLevelTag(_ html: String) -> Bool {
        html.containsMarker("<br", ignoringCase: true) || containsBlockContainerTag(html)
    }

    static func bodyParagraphs(fromPlainText text: String, excludingLeadingTitle title: String) -> [String] {
        let titleKey = normalizedTitleKey(title)
        guard !titleKey.isEmpty else { return paragraphs(fromPlainText: text) }

        return paragraphs(fromPlainText: text).enumerated().compactMap { index, paragraph in
            guard index < 6,
                  normalizedTitleKey(paragraph) == titleKey
            else {
                return paragraph
            }
            return nil
        }
    }

    static func isLikelyCollapsedChapterText(_ text: String) -> Bool {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.count >= 220 else { return false }

        let lines = normalized
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard lines.count <= 1 else { return false }

        let sentenceBreaks = normalized.reduce(into: 0) { count, character in
            if "。！？!?".contains(character) {
                count += 1
            }
        }
        return sentenceBreaks >= 6
    }

    static func normalizedChapterHTML(
        title: String,
        paragraphs: [String],
        language: String = "zh-Hant",
        titleReviewHTML: String? = nil
    ) -> String {
        let trimmedTitle = displayText(fromHTMLFragment: title)
        let escapedTitle = escapeHTML(trimmedTitle.isEmpty ? "Untitled" : trimmedTitle)
        let heading =
            trimmedTitle.isEmpty && titleReviewHTML == nil
            ? ""
            : "<h1>\(escapeHTML(trimmedTitle))\(titleReviewHTML ?? "")</h1>\n"
        let body = paragraphs.enumerated()
            .map { _, paragraph in
                "<p>\(escapeHTML(paragraph))</p>"
            }
            .joined(separator: "\n")

        return """
        <!DOCTYPE html>
        <html lang="\(language)">
        <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <title>\(escapedTitle)</title>
        </head>
        <body>
        <article id="reader-content">
        \(heading)\(body)
        </article>
        </body>
        </html>
        """
    }

    static func escapeHTML(_ text: String) -> String {
        var result = text
        result = result.replacingOccurrences(of: "&", with: "&amp;")
        result = result.replacingOccurrences(of: "<", with: "&lt;")
        result = result.replacingOccurrences(of: ">", with: "&gt;")
        result = result.replacingOccurrences(of: "\"", with: "&quot;")
        return result
    }

    static func normalizedTitleKey(_ text: String) -> String {
        compactTitle(text).lowercased()
    }

    /// A title's display text with every whitespace character removed — what decides whether
    /// two chapter titles are the same, and what the volume-separator rules match against.
    ///
    /// The same result as `displayText(fromHTMLFragment:)` followed by removing `\s+`, which
    /// is how every caller used to spell it: two regex replacements per title, each compiling
    /// an `NSRegularExpression`. A table-of-contents refresh normalizes every title of two
    /// 2 000-chapter lists several times, for every online book on the shelf, at launch — the
    /// CPU-exception reports (90 s of CPU within ~2 minutes of launch). Plain titles (no `&` or
    /// `<`, nearly all of them) skip the markup handling; whitespace goes in one scalar pass.
    static func compactTitle(_ text: String) -> String {
        let hasMarkup = text.utf8.contains { $0 == UInt8(ascii: "&") || $0 == UInt8(ascii: "<") }
        let display = hasMarkup ? displayText(fromHTMLFragment: text) : text
        var scalars = String.UnicodeScalarView()
        for scalar in display.unicodeScalars
        where !scalar.properties.isWhitespace && !titleBidiControls.contains(scalar.value) {
            scalars.append(scalar)
        }
        return String(scalars)
    }

    /// The directional controls `displayText` strips; `compactTitle` strips them on its fast
    /// path too.
    private static let titleBidiControls: Set<UInt32> = [
        0x061C, 0x200E, 0x200F,
        0x202A, 0x202B, 0x202C, 0x202D, 0x202E,
        0x2066, 0x2067, 0x2068, 0x2069,
        0xFEFF,
    ]

    private static func sentenceChunks(from text: String) -> [String] {
        var chunks: [String] = []
        var current = ""
        let strongBreaks = Set("。！？!?；;")
        let weakBreaks = Set("，,、")

        func flush() {
            let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                chunks.append(trimmed)
            }
            current = ""
        }

        for character in text {
            current.append(character)
            if strongBreaks.contains(character), current.count >= 180 {
                flush()
            } else if weakBreaks.contains(character), current.count >= 260 {
                flush()
            } else if current.count >= 360 {
                flush()
            }
        }

        flush()
        return chunks.isEmpty ? [text] : chunks
    }

    // MARK: - Duplicate Chapter Title

    /// Legado `ContentProcessor.getContent` 去除重复标题.
    ///
    /// Sources routinely repeat the chapter title as the first line of the content, so a reader
    /// that renders its own title heading shows it twice. Legado strips one leading occurrence
    /// with `^(\s|\p{P}|<bookName>)*<title> *\n?`; this is the same rule minus the book-name
    /// branch (the book name is not plumbed down to the chapter-render layer — add it here if a
    /// source turns up that prefixes the title with `書名` rather than punctuation, which the
    /// `\p{P}` branch already covers).
    ///
    /// Only the *leading* occurrence goes: a title that legitimately recurs mid-chapter stays.
    static func stripLeadingDuplicateTitle(_ text: String, title: String) -> String {
        guard let regex = duplicateTitlePrefixRegex(for: title) else { return text }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              match.range.location == 0,
              match.range.length > 0,
              match.range.length < ns.length   // never swallow the whole chapter
        else { return text }
        return ns.substring(from: match.range.length)
    }

    /// True when `candidate` is the chapter title and nothing else — used to drop the source's own
    /// `<h1>第1章 …</h1>` from an HTML chapter body, where a prefix regex cannot reach it.
    /// Whitespace is collapsed and surrounding punctuation ignored (`《第1章》` counts as a match),
    /// but the text must be the *whole* title: a paragraph merely starting with it is left alone.
    static func isDuplicateChapterTitle(_ candidate: String, title: String) -> Bool {
        let normalizedTitle = titleComparisonKey(title)
        guard !normalizedTitle.isEmpty else { return false }
        return titleComparisonKey(candidate) == normalizedTitle
    }

    private static func titleComparisonKey(_ text: String) -> String {
        text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined()
            .trimmingCharacters(in: .punctuationCharacters)
    }

    /// `^(\s|\p{P})*<title> *\n?`, with the title's own whitespace runs relaxed to `\s*` so
    /// "第1章  天资" still matches a content copy spelled "第1章 天资" (Legado does the same via
    /// `escapeRegex().replace(spaceRegex, "\\s*")`).
    ///
    /// One addition over Legado: trailing punctuation is consumed too, but only when the line ends
    /// right after it — otherwise `《第1章 …》` would leave a stray `》` behind (Legado's leading
    /// `\p{P}*` eats the opening bracket and nothing eats the closing one). The lookahead keeps
    /// prose safe: in `第1章 …，她愣住了。` the `，` is followed by text, so only the title goes.
    private static func duplicateTitlePrefixRegex(for title: String) -> NSRegularExpression? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let relaxedTitle = trimmed
            .split(whereSeparator: { $0.isWhitespace })
            .map { NSRegularExpression.escapedPattern(for: String($0)) }
            .joined(separator: "\\s*")
        guard !relaxedTitle.isEmpty else { return nil }
        let pattern = "^(?:\\s|\\p{P})*"
            + relaxedTitle
            + "(?:[ \\t]*\\p{P}+[ \\t]*(?=\\n|$))?[ \\t]*\\n?"
        return try? NSRegularExpression(pattern: pattern)
    }
}
