import Foundation
import SwiftSoup
import YueduCoreText
import YueduCoreTextTypography

/// The string the legacy engine laid an online chapter out in, rebuilt from the chapter as the
/// browser engine reads it, and where an offset in it lands in the browser engine's text (PLAN 3-5).
///
/// Every reading position, bookmark and highlight the legacy engine saved in an online chapter
/// counts UTF-16 units of one attributed string (`OnlineProviderAttributedStringBuilder`). That
/// string held characters the browser engine's text does not:
/// - a line for 上距 above a visible title;
/// - a line break after every block, the title's lines included;
/// - two characters for each 段評: a word joiner and the bubble's U+FFFC, or in the title a thin
///   space and the bubble;
/// - each list item's marker (`•\t`, `1.\t`, a bare `•` where the list style is none) and a
///   thin space;
/// - with 對話氣泡 on in horizontal text, a line break before each utterance of a paragraph it
///   split (`ReaderDialogueBubbleMarker`).
/// The replace rules then ran over all of it, those line breaks included, so a rule that reads
/// a line's edges (the presets that trim them) took out white space beside them. It also lacked the white space at the edges of each text node, which the legacy builder
/// trimmed and the engine keeps where CSS does. The rest is the same text: the same 繁簡 and
/// replace rules, a U+FFFC for each picture.
///
/// This rebuilds it: it walks the chapter's HTML as the browser engine was given it, block by
/// block and text node by text node as the legacy builder rendered it, and lines the walk up
/// with the engine's text, which gives each character both have its place in the engine. The
/// string is the walk's. Where the legacy builder read the chapter otherwise than the walk
/// does, an offset past that place is off by the difference: CSS in a source's markup the walk
/// does not read; a replace rule of the user's own that reads a line's edge where only the
/// legacy string had one; a rule that changes quote marks, since the legacy builder planned
/// the bubbles before the rules ran and this plans them after.
struct LegacyOnlineText: Equatable, Sendable {
    /// The rebuilt legacy string.
    let text: String
    /// The length of the browser engine's text, in UTF-16 units.
    let engineLength: Int
    /// The characters both strings have, in runs: each run's start in the legacy string, its
    /// start in the engine's text, and its length. Ascending in both.
    let runs: [Run]
    /// How many times the walk and the engine's text disagreed on a visible character; each
    /// is a place an offset past it may be off.
    let divergences: Int

    enum Failure: Error, Equatable {
        /// The engine's text is not the chapter the HTML holds: they disagree almost throughout.
        case unrelatedText
    }

    struct Run: Equatable, Sendable {
        let legacy: Int
        let engine: Int
        let length: Int
    }

    /// The browser engine's offset of the character at `legacyOffset` of the legacy string; for
    /// a character only the legacy string has, the engine's next character both have. Clamped
    /// to the engine's text.
    func offset(forLegacy legacyOffset: Int) -> Int {
        let index = lastRun { $0.legacy <= legacyOffset }
        if let index, legacyOffset < runs[index].legacy + runs[index].length {
            return runs[index].engine + legacyOffset - runs[index].legacy
        }
        let next = (index ?? -1) + 1
        return next < runs.count ? runs[next].engine : engineLength
    }

    /// Where a range of the legacy string ending at `legacyEnd` ends in the engine's text: just
    /// past the last character both have before it, so text only the engine has right after
    /// the range stays out of it. 0 when none comes before.
    func endOffset(forLegacy legacyEnd: Int) -> Int {
        guard let index = lastRun(where: { $0.legacy < legacyEnd }) else { return 0 }
        let run = runs[index]
        return run.engine + min(run.length, legacyEnd - run.legacy)
    }

    /// The legacy offset of the engine's character at `offset`; for a character only the engine
    /// has, the legacy string's next character both have.
    func legacyOffset(for offset: Int) -> Int {
        let index = lastRun { $0.engine <= offset }
        if let index, offset < runs[index].engine + runs[index].length {
            return runs[index].legacy + offset - runs[index].engine
        }
        let next = (index ?? -1) + 1
        return next < runs.count ? runs[next].legacy : (text as NSString).length
    }

    /// The last run `isBefore` holds for; it holds for a prefix of the runs.
    private func lastRun(where isBefore: (Run) -> Bool) -> Int? {
        var low = 0, high = runs.count
        while low < high {
            let middle = (low + high) / 2
            if isBefore(runs[middle]) { low = middle + 1 } else { high = middle }
        }
        return low > 0 ? low - 1 : nil
    }
}

extension LegacyOnlineText {
    /// The legacy string of the chapter the browser engine laid out from `html` (what
    /// `OnlineChapterHTML.prepared` gave it, with `rules`) as `engineText`
    /// (`BrowserChapterLayout.sourceText`), under `settings`.
    static func rebuilt(html: String, engineText: String, settings: ReaderRenderSettings,
                        rules: [ReplaceRule]) throws -> LegacyOnlineText {
        let document = try SwiftSoup.parse(html)
        var walk = Walk(style: settings.chapterTitleStyle)
        if let body = document.body() { try walk.visit(children: body) }
        let engine = Array(engineText.utf16)
        var aligned = Alignment(engine: engine, units: walk.units)
        try aligned.run()
        var cells = aligned.cells
        if settings.dialogueBubbleStyle.isEnabled, settings.writingMode == .horizontal {
            let breaks = bubbleBreaks(in: cells, bodyStart: aligned.bodyStart, style: settings.dialogueBubbleStyle)
            for location in breaks.reversed() {
                cells.insert(Cell(unit: 0x0A, engine: nil), at: location)
            }
        }
        for rule in lineRules(in: rules) {
            replay(rule, on: &cells, from: aligned.bodyStart)
        }
        return LegacyOnlineText(cells: cells, engineLength: engine.count, divergences: aligned.divergences)
    }

    private init(cells: [Cell], engineLength: Int, divergences: Int) {
        var runs: [Run] = []
        for (index, cell) in cells.enumerated() {
            guard let engine = cell.engine else { continue }
            if let last = runs.last, last.legacy + last.length == index, last.engine + last.length == engine {
                runs[runs.count - 1] = Run(legacy: last.legacy, engine: last.engine, length: last.length + 1)
            } else {
                runs.append(Run(legacy: index, engine: engine, length: 1))
            }
        }
        let units = cells.map(\.unit)
        self.init(text: String(utf16CodeUnits: units, count: units.count), engineLength: engineLength, runs: runs,
                  divergences: divergences)
    }

    // MARK: - 對話氣泡

    /// Where `ReaderDialogueBubbleMarker` broke the body's paragraphs: before every utterance
    /// but a paragraph's first, planned over the body with its quotes curled as the legacy
    /// builder's text had them.
    private static func bubbleBreaks(in cells: [Cell], bodyStart: Int, style: ReaderDialogueBubbleStyle) -> [Int] {
        guard bodyStart < cells.count else { return [] }
        let units = cells[bodyStart...].map(\.unit)
        let body = String(utf16CodeUnits: units, count: units.count)
        let ns = CJKTypographyProcessor.normalizeEnglishPunctuation(body) as NSString
        let dialogueRanges = DialogueHighlighter.dialogueRanges(in: ns)
        guard !dialogueRanges.isEmpty else { return [] }
        var planner = ReaderDialogueBubblePlanner(style: style)
        var breaks: [Int] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length),
                               options: [NSString.EnumerationOptions.byParagraphs, .substringNotRequired]) { _, paragraph, _, _ in
            guard paragraph.length > 0,
                  let segments = planner.plan(paragraph: paragraph, dialogueRanges: dialogueRanges, in: ns),
                  !(segments.count == 1 && segments[0].side != nil) else { return }
            for segment in segments.dropFirst() where segment.range.location > 0 {
                breaks.append(bodyStart + segment.range.location)
            }
        }
        return breaks.sorted()
    }

    // MARK: - The rules on the legacy string

    /// The legacy builder ran the rules over its whole string, its own line breaks included; the
    /// browser engine's text had them run over each paragraph (`OnlineChapterHTML`). Where the
    /// two differ (a bubble's break, a `<br>` ending a paragraph) a rule that reads a line's
    /// edges did what the engine's text never saw. Running them again over the rebuilt string
    /// does it there too, for the rules that change nothing they have already run over: the
    /// presets (廣告文字過濾, 合并多餘空行, the two line-edge trims) as a new install has them.
    /// Any other rule is not run again: where one read a line's edge, the rebuilt string lacks
/// what it did there.
    private static func lineRules(in rules: [ReplaceRule]) -> [ReplaceRule] {
        let presets = Set(ReplaceRuleStore.presetRules().map(\.unchangedKey))
        return rules.filter { $0.enabled && presets.contains($0.unchangedKey) }
    }

    /// `rule` run from the body's start, as the legacy builder ran it (`ReplaceRuleEngine.ruleEdits`
    /// over its whole string): what it takes out goes, what it puts in is the legacy string's own.
    private static func replay(_ rule: ReplaceRule, on cells: inout [Cell], from bodyStart: Int) {
        let units = cells.map(\.unit)
        let text = String(utf16CodeUnits: units, count: units.count)
        guard let edits = ReplaceRuleEngine.ruleEdits([rule], in: text, from: bodyStart).first else { return }
        for edit in edits.reversed() {
            cells.replaceSubrange(edit.range.location..<NSMaxRange(edit.range),
                                  with: edit.text.utf16.map { Cell(unit: $0, engine: nil) })
        }
    }
}

private extension ReplaceRule {
    /// What makes a rule the preset it started as.
    var unchangedKey: String { [id, pattern, replacement, String(isRegex)].joined(separator: "\u{1F}") }
}

/// A character of the rebuilt legacy string, and the engine's offset of it when the engine has it.
private struct Cell {
    let unit: UInt16
    let engine: Int?
}

// MARK: - Walking the chapter

/// The chapter's HTML as the legacy builder rendered it: its text, in order, with the
/// characters only the legacy string held between.
private struct Walk {
    enum Unit: Equatable {
        /// A character of the legacy builder's text that the engine shows too.
        case text(UInt16)
        /// A picture of the chapter's own: U+FFFC in both.
        case picture
        /// Characters only the legacy string held.
        case legacy(String)
        /// Where the title block ends and the body starts.
        case bodyStart
    }

    let style: ChapterTitleStyle
    private(set) var units: [Unit] = []
    /// The current block has content its line break would end.
    private var openLine = false
    /// A list item's marker, written before its first content.
    private var pendingMarker: String?
    /// The list items the walk is inside, and whether each has a block of its own inside.
    private var listItems: [Bool] = []

    init(style: ChapterTitleStyle) {
        self.style = style
    }

    private static let skipped: Set<String> = [
        "head", "script", "style", "noscript", "template", "title", "meta", "link", "rt", "rp", "iframe",
    ]
    private static let blocks: Set<String> = [
        "address", "article", "aside", "blockquote", "center", "dd", "details", "dir", "div", "dl", "dt",
        "fieldset", "figcaption", "figure", "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6", "header",
        "hgroup", "hr", "legend", "li", "main", "menu", "nav", "ol", "p", "pre", "section", "summary", "table",
        "tbody", "td", "tfoot", "th", "thead", "tr", "ul",
    ]
    /// The blocks that make a list item lay its children out as blocks (`NodeAttributedStringRenderer`,
    /// `.listItem`); in any other item, everything runs on in the item's line.
    private static let itemBlocks: Set<String> = [
        "p", "div", "section", "article", "aside", "header", "footer", "main", "nav", "figure", "figcaption",
        "address", "center", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote",
    ]
    private static let pictures: Set<String> = ["img", "svg", "video", "audio", "image"]
    /// The word joiner the legacy builder glued a 段評 to the character before it with.
    private static let glue = "\u{2060}"

    mutating func visit(children element: Element) throws {
        for node in element.getChildNodes() {
            if let text = node as? TextNode {
                content(text.getWholeText())
            } else if let child = node as? Element {
                try visit(child)
            }
        }
    }

    private mutating func visit(_ element: Element) throws {
        let tag = element.tagName().lowercased()
        let style = try Self.declarations(of: element)
        guard !Self.skipped.contains(tag), !element.hasAttr("hidden"), !style.contains("display:none") else { return }
        if element.hasClass(ReaderChapterTitleStyleSheet.titleClass)
            || element.hasClass(ReaderChapterTitleStyleSheet.templateClass) {
            try title(element)
            return
        }
        if tag == "br" {
            startContent()
            units.append(.text(0x2028))
            return
        }
        if tag == "hr" {
            // A rule is a line of its own, with no text.
            endLine()
            units.append(.legacy("\n"))
            return
        }
        if Self.pictures.contains(tag) {
            try picture(element)
            return
        }
        guard Self.blocks.contains(tag) || style.contains("display:block") else {
            try visit(children: element)
            return
        }
        // Inside a list item without blocks of its own, a block runs on in the item's line; a
        // list item in it still ends its line.
        let runsOn = listItems.last == false
        if !runsOn { endLine() }
        if tag == "li" {
            listItems.append(element.children().contains { Self.itemBlocks.contains($0.tagName().lowercased()) })
            pendingMarker = try Self.marker(of: element) + "\u{2009}"
        }
        try visit(children: element)
        if tag == "li" {
            listItems.removeLast()
            pendingMarker = nil
        }
        if !runsOn || tag == "li" { endLine() }
    }

    // MARK: Content

    /// A text node as the legacy builder kept it (`HTMLStyledASTRenderableNodeConverter`,
    /// `.trimTextNodeBoundaries`): runs of white space one space, a no-break space a space, the
    /// ends trimmed.
    private mutating func content(_ text: String) {
        let collapsed = text.replacingOccurrences(of: "[ \\t\\r\\n\\x{000C}]+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else { return }
        startContent()
        units += collapsed.utf16.map(Unit.text)
    }

    private mutating func picture(_ element: Element) throws {
        guard element.hasAttr(BrowserAddedContent.attributeName) else {
            startContent()
            units.append(.picture)
            return
        }
        guard try element.attr("src") != BrowserAddedPicture.chapterTitleName else { return }
        if try Self.declarations(of: element).contains("display:block") {
            // A 段評 card: a picture on a block of its own.
            endLine()
            startContent()
            units.append(.legacy("\u{FFFC}"))
            endLine()
            return
        }
        startContent()
        units.append(.legacy(Self.glue + "\u{FFFC}"))
    }

    private mutating func startContent() {
        if let marker = pendingMarker {
            units.append(.legacy(marker))
            pendingMarker = nil
        }
        openLine = true
    }

    private mutating func endLine() {
        guard openLine else { return }
        units.append(.legacy("\n"))
        openLine = false
    }

    // MARK: Title

    /// The reader's title as the legacy builder typeset it (`ChapterTitleAttributedBuilder`): a
    /// line for 上距, then its lines (a template's as its blocks give them, a design's the whole
    /// title on one), the title's 段評 after its last character, behind a thin space.
    private mutating func title(_ heading: Element) throws {
        guard style.visible else { return }
        endLine()
        if style.topSpacing > 0 { units.append(.legacy("\n")) }
        let designed = heading.hasClass(ReaderChapterTitleStyleSheet.designedClass)
        var reviews = 0
        for child in heading.getChildNodes() {
            if let text = child as? TextNode {
                content(text.getWholeText())
                continue
            }
            guard let element = child as? Element else { continue }
            let added = try element.select("img[\(BrowserAddedContent.attributeName)]").array()
            if element.tagName().lowercased() != "img", !added.isEmpty, Self.wholeText(element).allSatisfy(\.isWhitespace) {
                // A 段評 the title carries.
                reviews += try added.filter { try $0.attr("src") != BrowserAddedPicture.chapterTitleName }.count
                continue
            }
            if element.hasClass(ReaderChapterTitleStyleSheet.separatorClass) {
                // Hidden while 拆分標題 is on: the legacy builder split the title there, or kept it
                // whole in a design.
                if !style.splitEnabled {
                    // The legacy builder set the title whole, the space between its parts kept.
                    startContent()
                    units += Self.wholeText(element).utf16.map(Unit.text)
                } else if designed {
                    units.append(.legacy(Self.wholeText(element)))
                }
            } else if element.hasClass(ReaderChapterTitleStyleSheet.nameClass), style.splitEnabled, !designed {
                endLine()
                content(Self.wholeText(element))
            } else if element.hasClass(ReaderChapterTitleStyleSheet.numberClass) {
                content(Self.wholeText(element))
            } else {
                try visit(element)
            }
        }
        // A template's last block has ended its line; the title's 段評 go before that break.
        if reviews > 0, !openLine, case .legacy("\n") = units.last {
            units.removeLast()
            openLine = true
        }
        if reviews > 0 {
            units.append(.legacy("\u{2009}\u{FFFC}" + String(repeating: Self.glue + "\u{FFFC}", count: reviews - 1)))
        }
        endLine()
        units.append(.bodyStart)
    }

    private static func wholeText(_ element: Element) -> String {
        element.getChildNodes().map { node in
            if let text = node as? TextNode { return text.getWholeText() }
            if let child = node as? Element { return wholeText(child) }
            return ""
        }.joined()
    }

    // MARK: Styles

    /// The element's own style attribute, lower-cased, spaces taken out: `display: none` and
    /// `display: block` are read from it; a stylesheet's rules are not.
    private static func declarations(of element: Element) throws -> String {
        try element.attr("style").lowercased().replacingOccurrences(of: " ", with: "")
    }

    /// The legacy list marker (`HTMLAttributedStringBuilder`, `listBullet`): an ordered list's
    /// items by their place among the list's items, any other's a bullet and a tab; a bare
    /// bullet where the list style is none, which the item inherits from its list.
    private static func marker(of item: Element) throws -> String {
        guard try listStyleType(of: item) != "none" else { return "•" }
        guard let parent = item.parent(), parent.tagName().lowercased() == "ol" else { return "•\t" }
        var index = 1
        for sibling in parent.children() {
            if sibling === item { break }
            if sibling.tagName().lowercased() == "li" { index += 1 }
        }
        return "\(index).\t"
    }

    /// `list-style-type` as the item has it, from its own style attribute or the nearest
    /// ancestor's that sets it; the `list-style` shorthand sets it only to none.
    private static func listStyleType(of item: Element) throws -> String? {
        var node: Element? = item
        while let element = node {
            var type: String?
            for declaration in try element.attr("style").split(separator: ";") {
                let parts = declaration.split(separator: ":", maxSplits: 1)
                guard parts.count == 2 else { continue }
                let name = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
                let value = parts[1].trimmingCharacters(in: .whitespaces).lowercased()
                if name == "list-style-type" { type = value }
                if name == "list-style", value.split(whereSeparator: \.isWhitespace).contains("none") { type = "none" }
            }
            if let type { return type }
            node = element.parent()
        }
        return nil
    }
}

// MARK: - Lining the walk up with the engine's text

/// The legacy string: the walk's characters, each the engine has given its place there.
///
/// The walk reads the chapter as the legacy builder did, so where the two disagree on what
/// the chapter shows, the walk's reading stands: a stretch only the walk has goes into the
/// legacy string as its own, a stretch only the engine has stays out of it, and a stretch each
/// has a different one of is the walk's.
private struct Alignment {
    let engine: [UInt16]
    let units: [Walk.Unit]
    private(set) var cells: [Cell] = []
    private(set) var bodyStart = 0
    /// How many times the walk and the engine disagreed on a visible character.
    private(set) var divergences = 0
    private var position = 0
    private var unit = 0

    init(engine: [UInt16], units: [Walk.Unit]) {
        self.engine = engine
        self.units = units
    }

    private static let fffc: UInt16 = 0xFFFC
    /// How far ahead, in visible characters, the next place the two agree is looked for.
    private static let window = 2_000
    /// How many visible characters must agree to take two places as the same.
    private static let agreement = 6
    /// How many visible characters agreeing make two places the same for good, as both ending does.
    private static let lasting = 32

    /// More disagreements than this and the engine laid out other text than the walk read.
    private var divergenceBudget: Int { 32 + engine.count / 100 }

    mutating func run() throws {
        while unit < units.count {
            switch units[unit] {
            case .legacy, .bodyStart:
                emitWalk(upTo: unit + 1)
            case .picture:
                try take(Self.fffc)
            case .text(let character):
                try take(character)
            }
        }
        if engine[position...].contains(where: { !Self.isBlank($0) }) { divergences += 1 }
        position = engine.count
    }

    private mutating func take(_ character: UInt16) throws {
        while true {
            if position < engine.count, Self.same(engine[position], character) {
                cells.append(Cell(unit: engine[position], engine: position))
                position += 1
                unit += 1
                return
            }
            if Self.isBlank(character) {
                // White space the legacy builder kept and the engine's CSS did not.
                emitWalk(upTo: unit + 1)
                return
            }
            if position < engine.count, Self.isBlank(engine[position]) {
                // White space at a text node's edge: the legacy builder trimmed it.
                position += 1
                continue
            }
            divergences += 1
            guard divergences <= divergenceBudget else { throw LegacyOnlineText.Failure.unrelatedText }
            resynchronize()
            return
        }
    }

    /// The walk's units up to `end` as the legacy string's own characters.
    private mutating func emitWalk(upTo end: Int) {
        while unit < min(end, units.count) {
            switch units[unit] {
            case .legacy(let string): cells += string.utf16.map { Cell(unit: $0, engine: nil) }
            case .bodyStart: bodyStart = cells.count
            case .picture: cells.append(Cell(unit: Self.fffc, engine: nil))
            case .text(let character): cells.append(Cell(unit: character, engine: nil))
            }
            unit += 1
        }
    }

    /// The walk and the engine disagree on a visible character. Finds the nearest place past a
    /// stretch of the walk, of the engine, or of both where they agree again for good, and goes
    /// there; where none agrees for good in sight, the one that agrees longest.
    private mutating func resynchronize() {
        var walkAhead: Int? = unit
        var engineAhead: Int? = position < engine.count ? position : nil
        var best: (walk: Int, engine: Int, length: Int)?
        search: for _ in 1...Self.window {
            walkAhead = walkAhead.flatMap(nextVisibleWalkIndex)
            engineAhead = engineAhead.flatMap(nextVisibleEngineIndex)
            if walkAhead == nil, engineAhead == nil { break }
            let candidates = [(unit, engineAhead), (walkAhead, position), (walkAhead, engineAhead)]
            for case let (walk?, engine?) in candidates {
                let agreement = agreement(walkAt: walk, engineAt: engine)
                if agreement == Self.lasting {
                    best = (walk, engine, agreement)
                    break search
                }
                if agreement >= Self.agreement, agreement > best?.length ?? 0 {
                    best = (walk, engine, agreement)
                }
            }
        }
        guard let best else {
            // Nowhere in sight: the walk's character is its own.
            emitWalk(upTo: unit + 1)
            return
        }
        emitWalk(upTo: best.walk)
        position = best.engine
    }

    /// The walk's next visible unit after `index`, or its end; nil past its end.
    private func nextVisibleWalkIndex(after index: Int) -> Int? {
        guard index < units.count else { return nil }
        var next = index + 1
        while next < units.count, !isVisible(units[next]) { next += 1 }
        return next
    }

    /// The engine's next visible character after `index`, or its end; nil past its end.
    private func nextVisibleEngineIndex(after index: Int) -> Int? {
        guard index < engine.count else { return nil }
        var next = index + 1
        while next < engine.count, Self.isBlank(engine[next]) { next += 1 }
        return next
    }

    private func isVisible(_ unit: Walk.Unit) -> Bool {
        switch unit {
        case .text(let character): !Self.isBlank(character)
        case .picture: true
        case .legacy, .bodyStart: false
        }
    }

    /// For how many visible characters the walk's text from `walkAt` and the engine's from
    /// `engineAt` agree, up to `lasting`; `lasting` too when both end together.
    private func agreement(walkAt: Int, engineAt: Int) -> Int {
        var walkIndex = walkAt, engineIndex = engineAt, matched = 0
        while matched < Self.lasting {
            var character: UInt16?
            while walkIndex < units.count, character == nil {
                switch units[walkIndex] {
                case .text(let value) where !Self.isBlank(value): character = value
                case .picture: character = Self.fffc
                default: walkIndex += 1
                }
            }
            while engineIndex < engine.count, Self.isBlank(engine[engineIndex]) { engineIndex += 1 }
            guard let character, engineIndex < engine.count else {
                return character == nil && engineIndex >= engine.count ? Self.lasting : matched
            }
            guard Self.same(engine[engineIndex], character) else { return matched }
            matched += 1
            walkIndex += 1
            engineIndex += 1
        }
        return matched
    }

    /// White space either builder may keep or drop at a text node's edge.
    private static func isBlank(_ character: UInt16) -> Bool {
        switch character {
        case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000: true
        default: false
        }
    }

    private static func same(_ engine: UInt16, _ walk: UInt16) -> Bool {
        engine == walk || (isBlank(engine) && isBlank(walk))
    }
}
