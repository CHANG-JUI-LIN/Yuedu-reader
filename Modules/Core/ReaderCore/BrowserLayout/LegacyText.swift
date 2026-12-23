import Foundation
import YueduCoreText
import YueduCoreTextTypography

/// The browser engine's resource for a book whose places the legacy engine saved: it rebuilds the
/// legacy string of a chapter it gave the engine, laid out as `engineText`
/// (`BrowserChapterLayout.sourceText`). Nil for a chapter it has not prepared.
@MainActor
protocol LegacyTextRebuilding: AnyObject {
    func legacyText(forChapter index: Int, engineText: String) throws -> LegacyText?
}

/// The string a legacy builder laid a chapter out in, rebuilt from the chapter as the browser
/// engine reads it, and where an offset in it lands in the browser engine's text (PLAN 3-5, 4-0).
///
/// Every place the legacy engine saved counts UTF-16 units of the string its builder made; the
/// browser engine counts its own text. A rebuild (`LegacyOnlineText` for an online chapter) walks
/// the chapter as that builder read it, into `Unit`s: the characters both show, and between them
/// the ones only the legacy string held. `Alignment` lines the walk up with the engine's text,
/// which gives each character both have its place in the engine.
struct LegacyText: Equatable, Sendable {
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
    /// The string with 對話氣泡's breaks the other way: without them where this one has them, with them
    /// where it has none. A place saved before the bubbles were turned on or off, or the text vertical
    /// or horizontal, counts that one. Empty where the chapter reads the same either way; an array,
    /// which a structure can hold of itself.
    private(set) var otherBubbles: [LegacyText] = []

    enum Failure: Error, Equatable {
        /// The engine's text is not the chapter the HTML holds: they disagree almost throughout,
        /// or, in a short one, throughout.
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

extension LegacyText {
    init(cells: [Cell], engineLength: Int, divergences: Int) {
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

    /// A character of the rebuilt legacy string, and the engine's offset of it when the engine has it.
    struct Cell {
        let unit: UInt16
        let engine: Int?
    }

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
}

extension LegacyText {
    // MARK: - Lining the walk up with the engine's text

    /// The legacy string: the walk's characters, each the engine has given its place there.
    ///
    /// The walk reads the chapter as the legacy builder did, so where the two disagree on what
    /// the chapter shows, the walk's reading stands: a stretch only the walk has goes into the
    /// legacy string as its own, a stretch only the engine has stays out of it, and a stretch each
    /// has a different one of is the walk's.
    struct Alignment {
        let engine: [UInt16]
        let units: [Unit]
        private(set) var cells: [Cell] = []
        private(set) var bodyStart = 0
        /// How many times the walk and the engine disagreed on a visible character.
        private(set) var divergences = 0
        private var position = 0
        private var unit = 0

        init(engine: [UInt16], units: [Unit]) {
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
            // Both ending is agreeing for good (`agreement`), so two short texts with nothing in
            // common line up at their ends for one divergence.
            guard cells.contains(where: { $0.engine != nil && !Self.isBlank($0.unit) })
                    || !engine.contains(where: { !Self.isBlank($0) }) else { throw Failure.unrelatedText }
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
                guard divergences <= divergenceBudget else { throw Failure.unrelatedText }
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

        private func isVisible(_ unit: Unit) -> Bool {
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
}

extension LegacyText {
    // MARK: - 對話氣泡

    /// The legacy string under `settings`, with the one 對話氣泡 the other way gives
    /// (`otherBubbles`). `string` makes it, with the bubbles' breaks or without: the legacy builders
    /// put them in with 對話氣泡 on, in horizontal text.
    static func rebuilt(settings: ReaderRenderSettings, string: (_ breaksDialogue: Bool) -> LegacyText) -> LegacyText {
        let breaksDialogue = settings.dialogueBubbleStyle.isEnabled && settings.writingMode == .horizontal
        var rebuilt = string(breaksDialogue)
        let other = string(!breaksDialogue)
        if other.text != rebuilt.text { rebuilt.otherBubbles = [other] }
        return rebuilt
    }

    /// The line break `ReaderDialogueBubbleMarker` put before every utterance of a paragraph but its
    /// first, into the legacy string from `bodyStart`.
    /// `curlsQuotes`: planned over the text with its quotes curled, as the text of the legacy
    /// renderer of an online chapter or a Markdown section had them (`NodeAttributedStringRenderer`);
    /// the TXT builder planned over its text as written, where a straight quote opens nothing.
    static func insertDialogueBubbleBreaks(into cells: inout [Cell], from bodyStart: Int, style: ReaderDialogueBubbleStyle,
                                           curlsQuotes: Bool) {
        for location in dialogueBubbleBreaks(in: cells, from: bodyStart, style: style, curlsQuotes: curlsQuotes).reversed() {
            cells.insert(Cell(unit: 0x0A, engine: nil), at: location)
        }
    }

    private static func dialogueBubbleBreaks(in cells: [Cell], from bodyStart: Int, style: ReaderDialogueBubbleStyle,
                                             curlsQuotes: Bool) -> [Int] {
        guard bodyStart < cells.count else { return [] }
        let units = cells[bodyStart...].map(\.unit)
        let body = String(utf16CodeUnits: units, count: units.count)
        let ns = (curlsQuotes ? CJKTypographyProcessor.normalizeEnglishPunctuation(body) : body) as NSString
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
}
