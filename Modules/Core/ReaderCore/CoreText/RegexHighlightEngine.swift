import YueduCoreText
import YueduCoreTextTypography
import CoreText
import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

enum RegexHighlightError: Error, Equatable, Sendable {
    case invalidPattern(ruleID: String, message: String)
    case patternTooLong(ruleID: String, maximum: Int)
}

enum RegexHighlightDiagnostic: Equatable, Sendable {
    case matchLimitExceeded(ruleID: String, maximum: Int)
}

struct RegexHighlightSegment: Equatable, Sendable {
    var range: NSRange
    var style: ReaderStyleRuleStyle
    var contributingRuleIDs: [String]
    /// The whole match `style.text.gradient` runs across, when it has one. `range` is only
    /// the stretch of that match where the same rules overlap, so the colours of a match
    /// cut in pieces by another rule still run on from piece to piece.
    var gradientRange: NSRange?
}

struct RegexHighlightResult: Equatable, Sendable {
    var segments: [RegexHighlightSegment]
    var diagnostics: [RegexHighlightDiagnostic]
}

/// Immutable value attached to highlighted attributed-string runs. The drawing
/// pipeline consumes it without consulting mutable settings, so a page/chunk is
/// always rendered with the same style revision it was built with.
final class RegexHighlightDecoration: NSObject, NSCopying, @unchecked Sendable {
    static let attributeKey = RegexHighlightEngine.decorationAttributeKey

    let style: ReaderStyleDecorationStyle
    let assetRevision: UInt64

    init(style: ReaderStyleDecorationStyle, assetRevision: UInt64) {
        self.style = style
        self.assetRevision = assetRevision
    }

    func copy(with zone: NSZone? = nil) -> Any { self }
}

enum RegexHighlightEngine {
    static let maximumPatternLength = 2_048
    static let maximumMatchesPerRule = 10_000
    static let decorationAttributeKey = NSAttributedString.Key("YDRegexHighlightDecoration")
    static let originalAttributesKey = NSAttributedString.Key("YDRegexHighlightOriginalAttributes")

    private static let expressionCache = RegexHighlightExpressionCache()

    static func compile(_ rule: RegexHighlightRule) throws -> NSRegularExpression {
        guard rule.pattern.utf16.count <= maximumPatternLength else {
            throw RegexHighlightError.patternTooLong(
                ruleID: rule.id,
                maximum: maximumPatternLength
            )
        }

        let key = RegexHighlightExpressionCache.Key(
            ruleID: rule.id,
            pattern: rule.pattern,
            optionRawValue: rule.options.rawValue
        )
        if let cached = expressionCache.value(for: key) {
            return cached
        }

        var options: NSRegularExpression.Options = []
        if rule.options.contains(.caseInsensitive) {
            options.insert(.caseInsensitive)
        }

        do {
            let expression = try NSRegularExpression(pattern: rule.pattern, options: options)
            return expressionCache.insertIfAbsent(expression, for: key)
        } catch {
            throw RegexHighlightError.invalidPattern(
                ruleID: rule.id,
                message: error.localizedDescription
            )
        }
    }

    static func evaluate(
        text: String,
        rules: [RegexHighlightRule],
        appearance: ReaderStyleAppearance
    ) throws -> RegexHighlightResult {
        let nsText = text as NSString
        var evaluatedMatches: [EvaluatedMatch] = []
        var diagnostics: [RegexHighlightDiagnostic] = []

        for (ruleIndex, rule) in rules.enumerated() where rule.isEnabled {
            let expression = try compile(rule)
            let outcome = matches(
                expression: expression,
                in: nsText,
                paragraphLocal: rule.options.contains(.doesNotCrossParagraph)
            )

            if outcome.exceededLimit {
                diagnostics.append(
                    .matchLimitExceeded(
                        ruleID: rule.id,
                        maximum: maximumMatchesPerRule
                    )
                )
                continue
            }

            let style = appearance == .light ? rule.lightStyle : rule.darkStyle
            evaluatedMatches.append(contentsOf: outcome.ranges.map {
                EvaluatedMatch(
                    range: $0,
                    ruleIndex: ruleIndex,
                    ruleID: rule.id,
                    style: style
                )
            })
        }

        return RegexHighlightResult(
            segments: cascade(matches: evaluatedMatches),
            diagnostics: diagnostics
        )
    }

    /// Where `rule` marks `text`, as `evaluate` finds it before the rules cascade. None past the
    /// match limit, where `evaluate` paints none.
    static func matchRanges(of rule: RegexHighlightRule, in text: String) throws -> [NSRange] {
        matches(
            expression: try compile(rule),
            in: text as NSString,
            paragraphLocal: rule.options.contains(.doesNotCrossParagraph)
        ).ranges
    }

    @discardableResult
    static func apply(
        configuration: RegexHighlightConfiguration,
        appearance: ReaderStyleAppearance,
        assetRevision: UInt64 = 0,
        to attributedString: NSMutableAttributedString
    ) throws -> RegexHighlightResult {
        restoreOriginalAttributes(in: attributedString)
        let fullRange = NSRange(location: 0, length: attributedString.length)
        if fullRange.length > 0 {
            attributedString.removeAttribute(decorationAttributeKey, range: fullRange)
        }

        guard configuration.isEnabled else {
            return RegexHighlightResult(segments: [], diagnostics: [])
        }

        let result = try evaluate(
            text: attributedString.string,
            rules: configuration.evaluationRules,
            appearance: appearance
        )

        for segment in result.segments {
            applyTextStyle(segment.style.text, range: segment.range, to: attributedString)
            if let gradient = segment.style.text.effectiveGradient, let match = segment.gradientRange {
                applyGradient(gradient, across: match, range: segment.range, to: attributedString)
            }
            if !segment.style.decoration.isEmpty {
                attributedString.addAttribute(
                    decorationAttributeKey,
                    value: RegexHighlightDecoration(
                        style: segment.style.decoration,
                        assetRevision: assetRevision
                    ),
                    range: segment.range
                )
            }
        }
        return result
    }

    private static func matches(
        expression: NSRegularExpression,
        in text: NSString,
        paragraphLocal: Bool
    ) -> (ranges: [NSRange], exceededLimit: Bool) {
        let searchRanges = paragraphLocal
            ? paragraphContentRanges(in: text)
            : [NSRange(location: 0, length: text.length)]
        var ranges: [NSRange] = []
        ranges.reserveCapacity(min(text.length, maximumMatchesPerRule))
        var exceededLimit = false

        for searchRange in searchRanges {
            guard !exceededLimit else { break }
            expression.enumerateMatches(
                in: text as String,
                options: [],
                range: searchRange
            ) { result, _, stop in
                guard let result else { return }
                if ranges.count == maximumMatchesPerRule {
                    exceededLimit = true
                    stop.pointee = true
                    return
                }
                // Zero-width matches count toward the deterministic rule limit,
                // but cannot produce an attributed-string segment.
                ranges.append(result.range)
            }
        }

        if exceededLimit {
            return ([], true)
        }
        return (ranges.filter { $0.length > 0 }, false)
    }

    private static func paragraphContentRanges(in text: NSString) -> [NSRange] {
        guard text.length > 0 else { return [NSRange(location: 0, length: 0)] }

        var result: [NSRange] = []
        var cursor = 0
        while cursor < text.length {
            var paragraphStart = 0
            var paragraphEnd = 0
            var contentsEnd = 0
            text.getParagraphStart(
                &paragraphStart,
                end: &paragraphEnd,
                contentsEnd: &contentsEnd,
                for: NSRange(location: cursor, length: 0)
            )
            result.append(
                NSRange(
                    location: paragraphStart,
                    length: max(0, contentsEnd - paragraphStart)
                )
            )
            cursor = paragraphEnd > cursor ? paragraphEnd : cursor + 1
        }
        return result
    }

    private static func cascade(matches: [EvaluatedMatch]) -> [RegexHighlightSegment] {
        guard !matches.isEmpty else { return [] }

        var starts: [Int: [(ruleIndex: Int, range: NSRange)]] = [:]
        var ends: [Int: [Int]] = [:]
        var boundaries = Set<Int>()
        var stylesByRuleIndex: [Int: ReaderStyleRuleStyle] = [:]
        var IDsByRuleIndex: [Int: String] = [:]

        for match in matches where match.range.length > 0 {
            let lower = match.range.location
            let upper = NSMaxRange(match.range)
            guard lower >= 0, upper > lower else { continue }
            starts[lower, default: []].append((match.ruleIndex, match.range))
            ends[upper, default: []].append(match.ruleIndex)
            boundaries.insert(lower)
            boundaries.insert(upper)
            stylesByRuleIndex[match.ruleIndex] = match.style
            IDsByRuleIndex[match.ruleIndex] = match.ruleID
        }

        let sortedBoundaries = boundaries.sorted()
        guard sortedBoundaries.count >= 2 else { return [] }

        var activeCounts: [Int: Int] = [:]
        // One rule's matches never overlap, so each active rule has one match in play.
        var activeRanges: [Int: NSRange] = [:]
        var segments: [RegexHighlightSegment] = []

        for boundaryIndex in 0..<(sortedBoundaries.count - 1) {
            let lower = sortedBoundaries[boundaryIndex]
            let upper = sortedBoundaries[boundaryIndex + 1]

            for ruleIndex in ends[lower, default: []] {
                let nextCount = (activeCounts[ruleIndex] ?? 0) - 1
                if nextCount > 0 {
                    activeCounts[ruleIndex] = nextCount
                } else {
                    activeCounts.removeValue(forKey: ruleIndex)
                    activeRanges.removeValue(forKey: ruleIndex)
                }
            }
            for start in starts[lower, default: []] {
                activeCounts[start.ruleIndex, default: 0] += 1
                activeRanges[start.ruleIndex] = start.range
            }

            let activeRuleIndices = activeCounts.keys.sorted()
            guard upper > lower, !activeRuleIndices.isEmpty else { continue }

            var mergedStyle = ReaderStyleRuleStyle()
            var gradientRange: NSRange?
            var contributingIDs: [String] = []
            var seenIDs = Set<String>()
            for ruleIndex in activeRuleIndices {
                guard let style = stylesByRuleIndex[ruleIndex],
                      let ruleID = IDsByRuleIndex[ruleIndex] else { continue }
                mergedStyle.mergeCascade(style)
                // Whichever later rule colours the text decides, gradient or plain.
                if style.text.effectiveGradient != nil {
                    gradientRange = activeRanges[ruleIndex]
                } else if style.text.colorHex != nil {
                    gradientRange = nil
                }
                if seenIDs.insert(ruleID).inserted {
                    contributingIDs.append(ruleID)
                }
            }

            let segment = RegexHighlightSegment(
                range: NSRange(location: lower, length: upper - lower),
                style: mergedStyle,
                contributingRuleIDs: contributingIDs,
                gradientRange: gradientRange
            )
            if let last = segments.last,
               NSMaxRange(last.range) == segment.range.location,
               last.style == segment.style,
               last.contributingRuleIDs == segment.contributingRuleIDs,
               last.gradientRange == segment.gradientRange {
                segments[segments.count - 1].range.length += segment.range.length
            } else {
                segments.append(segment)
            }
        }

        return segments
    }

    private static func applyTextStyle(
        _ style: ReaderStyleTextStyle,
        range: NSRange,
        to attributedString: NSMutableAttributedString
    ) {
        let keys = style.overwrittenAttributeKeys
        guard !keys.isEmpty, range.length > 0 else { return }

        var runs: [(range: NSRange, attributes: [NSAttributedString.Key: Any])] = []
        attributedString.enumerateAttributes(in: range, options: []) { attributes, runRange, _ in
            runs.append((runRange, attributes))
        }

        for run in runs {
            var present: [NSAttributedString.Key: Any] = [:]
            var absent = Set<NSAttributedString.Key>()
            for key in keys {
                if let value = run.attributes[key] {
                    present[key] = value
                } else {
                    absent.insert(key)
                }
            }
            attributedString.addAttribute(
                originalAttributesKey,
                value: RegexHighlightOriginalAttributes(present: present, absent: absent),
                range: run.range
            )

            if style.overwritesFont {
                let current = run.attributes[.font] as? PlatformFont
                    ?? PlatformFont.systemFont(ofSize: PlatformFont.systemFontSize)
                attributedString.addAttribute(
                    .font,
                    value: resolvedFont(from: current, style: style),
                    range: run.range
                )
            }
            // A gradient colours the run itself, character by character (`applyGradient`).
            if let colorHex = style.colorHex, style.effectiveGradient == nil {
                attributedString.addAttribute(
                    .foregroundColor,
                    value: color(hex: colorHex),
                    range: run.range
                )
            }
            if let letterSpacing = style.letterSpacing {
                attributedString.addAttribute(
                    .kern,
                    value: NSNumber(value: letterSpacing),
                    range: run.range
                )
            }
            if let lineHeight = style.lineHeight {
                let paragraphStyle = (run.attributes[.paragraphStyle] as? NSParagraphStyle)?
                    .mutableCopy() as? NSMutableParagraphStyle
                    ?? NSMutableParagraphStyle()
                paragraphStyle.minimumLineHeight = lineHeight
                paragraphStyle.maximumLineHeight = lineHeight
                attributedString.addAttribute(
                    .paragraphStyle,
                    value: paragraphStyle,
                    range: run.range
                )
            }
            if let underline = style.underline {
                setLineStyle(underline, key: .underlineStyle, range: run.range, in: attributedString)
            }
            if let strikethrough = style.strikethrough {
                setLineStyle(
                    strikethrough,
                    key: .strikethroughStyle,
                    range: run.range,
                    in: attributedString
                )
            }
        }
    }

    /// How many colours a gradient is cut into along one match. Neighbouring characters
    /// that land on the same one share an attribute run, so a long match costs CoreText a
    /// bounded number of runs however many characters it has.
    static let gradientColorSteps = 48

    /// 漸層文字: gives each character of `range` its colour along `gradient`, by where it
    /// sits in `match` — the first character the first stop, the last the last. The
    /// colour goes on as `.foregroundColor`, which CoreText and the browser engine both
    /// paint themselves: justified lines, both writing modes and every page mode get it
    /// with no drawing of ours, and a match broken over lines or pages carries on where
    /// it left off. A character is one flat colour.
    private static func applyGradient(
        _ gradient: ReaderStyleGradient,
        across match: NSRange,
        range: NSRange,
        to attributedString: NSMutableAttributedString
    ) {
        guard range.length > 0 else { return }
        let text = attributedString.mutableString
        let lastStep = gradientColorSteps - 1
        let span = Double(max(match.length - 1, 1))
        // Stops run along the text; an angle pointing back the way the text came (CSS
        // `to left`) starts them from the far end.
        let isReversed = sin(gradient.angleDegrees * .pi / 180) < -0.001
        var colors: [Int: PlatformColor] = [:]

        func paint(step: Int, from start: Int, to end: Int) {
            guard end > start, step >= 0 else { return }
            let painted: PlatformColor
            if let cached = colors[step] {
                painted = cached
            } else {
                guard let hex = gradient.colorHex(at: Double(step) / Double(lastStep)) else { return }
                painted = color(hex: hex)
                colors[step] = painted
            }
            attributedString.addAttribute(
                .foregroundColor,
                value: painted,
                range: NSRange(location: start, length: end - start)
            )
        }

        let upperBound = NSMaxRange(range)
        var runStart = range.location
        var runStep = -1
        var index = range.location
        while index < upperBound {
            var progress = min(max(Double(index - match.location) / span, 0), 1)
            if isReversed { progress = 1 - progress }
            let step = Int((progress * Double(lastStep)).rounded())
            if step != runStep {
                paint(step: runStep, from: runStart, to: index)
                runStart = index
                runStep = step
            }
            // Whole characters: a surrogate pair or a base with its marks is one colour.
            index = max(NSMaxRange(text.rangeOfComposedCharacterSequence(at: index)), index + 1)
        }
        paint(step: runStep, from: runStart, to: upperBound)
    }

    private static func restoreOriginalAttributes(
        in attributedString: NSMutableAttributedString
    ) {
        let fullRange = NSRange(location: 0, length: attributedString.length)
        guard fullRange.length > 0 else { return }

        var savedRuns: [(range: NSRange, saved: RegexHighlightOriginalAttributes)] = []
        attributedString.enumerateAttribute(
            originalAttributesKey,
            in: fullRange,
            options: []
        ) { value, range, _ in
            guard let saved = value as? RegexHighlightOriginalAttributes else { return }
            savedRuns.append((range, saved))
        }

        for run in savedRuns {
            for (key, value) in run.saved.present {
                attributedString.addAttribute(key, value: value, range: run.range)
            }
            for key in run.saved.absent {
                attributedString.removeAttribute(key, range: run.range)
            }
        }
        attributedString.removeAttribute(originalAttributesKey, range: fullRange)
    }

    private static func setLineStyle(
        _ enabled: Bool,
        key: NSAttributedString.Key,
        range: NSRange,
        in attributedString: NSMutableAttributedString
    ) {
        if enabled {
            attributedString.addAttribute(
                key,
                value: NSUnderlineStyle.single.rawValue,
                range: range
            )
        } else {
            attributedString.removeAttribute(key, range: range)
        }
    }

    private static func resolvedFont(
        from publisherFont: PlatformFont,
        style: ReaderStyleTextStyle
    ) -> PlatformFont {
        let size = max(CGFloat(style.fontSize ?? Double(publisherFont.pointSize)), 0.01)
        // Cascade entries carry a concrete point size, so a rule with its own 字級 must
        // re-attach them — otherwise CJK fallback glyphs keep the body size. Done before
        // the italic pass, whose synthesized shear lives in the font matrix and would not
        // survive being rebuilt from a descriptor.
        var font = ReaderFontCascade.preservingPrimary(
            style.fontPostScriptName.flatMap { PlatformFont(name: $0, size: size) }
                ?? publisherFont.withSize(size),
            size: size
        )

        // Weight and italic are resolved in two passes, weight first. Asking CoreText for both at
        // once makes it match the pair or nothing: a CJK family has no italic face anywhere, so the
        // unsatisfiable italic dropped the weight along with it — which is why 字重 also looked dead
        // whenever 斜體 was on.
        if let fontWeight = style.fontWeight {
            font = applyingWeight(uiFontWeight(from: fontWeight), to: font, size: size)
        }
        if let italic = style.italic {
            font = applyingItalic(italic, to: font, size: size)
        }
        return font
    }

    private static func applyingWeight(
        _ weight: PlatformFont.Weight,
        to font: PlatformFont,
        size: CGFloat
    ) -> PlatformFont {
        var traits = font.fontDescriptor.symbolicTraits
        if weight.rawValue >= PlatformFont.Weight.semibold.rawValue {
            traits.insert(.traitBold)
        } else {
            traits.remove(.traitBold)
        }
        var descriptor = font.fontDescriptor.addingAttributes([
            .traits: [PlatformFontDescriptor.TraitKey.weight: weight],
        ])
        if let withTraits = descriptor.withSymbolicTraitsIfAvailable(traits) {
            descriptor = withTraits
        }
        return PlatformFont.resolving(descriptor, size: size)
    }

    /// CJK families ship no italic face, and CoreText answers an unsatisfiable italic request by
    /// silently handing back the upright font — the reason 斜體 did nothing on a Chinese book.
    /// Fall back to the same synthesized slant the EPUB/HTML path already uses for upright-only
    /// embedded fonts; glyph advances are unchanged by the shear, so pagination does not move.
    private static func applyingItalic(
        _ italic: Bool,
        to font: PlatformFont,
        size: CGFloat
    ) -> PlatformFont {
        var traits = font.fontDescriptor.symbolicTraits
        guard italic else {
            traits.remove(.traitItalic)
            let descriptor = font.fontDescriptor.withSymbolicTraitsIfAvailable(traits) ?? font.fontDescriptor
            // An identity matrix is required to undo a *synthesized* slant: the shear rides along
            // in the descriptor, so re-creating the font without one keeps rendering it italic.
            //
            // It rides along invisibly. As of iOS 26 `fontDescriptor.matrix` reads identity and
            // `.matrix` is absent from `fontAttributes` even for a font whose `CTFontGetMatrix`
            // is sheared and whose glyphs rasterize slanted — and a font rebuilt from that
            // descriptor comes back sheared. Verify a slant with `CTFontGetMatrix`, never with
            // the descriptor, or this branch looks like dead code.
            var identity = CGAffineTransform.identity
            return CTFontCreateWithFontDescriptor(
                descriptor as CTFontDescriptor,
                size,
                &identity
            ) as PlatformFont
        }

        traits.insert(.traitItalic)
        if let descriptor = font.fontDescriptor.withSymbolicTraitsIfAvailable(traits) {
            let candidate = PlatformFont.resolving(descriptor, size: size)
            if candidate.fontDescriptor.symbolicTraits.contains(.traitItalic) {
                return candidate
            }
        }
        return FontTraits.synthesizedObliqueFont(from: font)
    }

    private static func uiFontWeight(from cssWeight: Int) -> PlatformFont.Weight {
        switch cssWeight {
        case ..<450: return .regular
        case 450..<550: return .medium
        case 550..<650: return .semibold
        case 650..<750: return .bold
        case 750..<850: return .heavy
        default: return .black
        }
    }

    private static func color(hex: UInt32) -> PlatformColor {
        PlatformColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

private struct EvaluatedMatch {
    var range: NSRange
    var ruleIndex: Int
    var ruleID: String
    var style: ReaderStyleRuleStyle
}

private final class RegexHighlightOriginalAttributes: NSObject, NSCopying, @unchecked Sendable {
    let present: [NSAttributedString.Key: Any]
    let absent: Set<NSAttributedString.Key>

    init(
        present: [NSAttributedString.Key: Any],
        absent: Set<NSAttributedString.Key>
    ) {
        self.present = present
        self.absent = absent
    }

    func copy(with zone: NSZone? = nil) -> Any { self }
}

private final class RegexHighlightExpressionCache: @unchecked Sendable {
    struct Key: Hashable {
        var ruleID: String
        var pattern: String
        var optionRawValue: Int
    }

    private let lock = NSLock()
    private var storage: [Key: NSRegularExpression] = [:]

    func value(for key: Key) -> NSRegularExpression? {
        lock.lock()
        defer { lock.unlock() }
        return storage[key]
    }

    func insertIfAbsent(
        _ expression: NSRegularExpression,
        for key: Key
    ) -> NSRegularExpression {
        lock.lock()
        defer { lock.unlock() }
        if let existing = storage[key] {
            return existing
        }
        storage[key] = expression
        return expression
    }
}

private extension ReaderStyleRuleStyle {
    mutating func mergeCascade(_ later: ReaderStyleRuleStyle) {
        text.mergeCascade(later.text)
        decoration.mergeCascade(later.decoration)
    }
}

private extension ReaderStyleTextStyle {
    var overwritesFont: Bool {
        fontPostScriptName != nil || fontSize != nil || fontWeight != nil || italic != nil
    }

    var overwrittenAttributeKeys: Set<NSAttributedString.Key> {
        var keys = Set<NSAttributedString.Key>()
        if overwritesFont { keys.insert(.font) }
        if colorHex != nil || effectiveGradient != nil { keys.insert(.foregroundColor) }
        if letterSpacing != nil { keys.insert(.kern) }
        if lineHeight != nil { keys.insert(.paragraphStyle) }
        if underline != nil { keys.insert(.underlineStyle) }
        if strikethrough != nil { keys.insert(.strikethroughStyle) }
        return keys
    }

    mutating func mergeCascade(_ later: ReaderStyleTextStyle) {
        // A later rule's plain colour replaces an earlier gradient, and the other way round.
        if let value = later.colorHex {
            colorHex = value
            gradient = nil
        }
        if let value = later.effectiveGradient { gradient = value }
        if let value = later.fontPostScriptName { fontPostScriptName = value }
        if let value = later.fontSize { fontSize = value }
        if let value = later.fontWeight { fontWeight = value }
        if let value = later.italic { italic = value }
        if let value = later.letterSpacing { letterSpacing = value }
        if let value = later.lineHeight { lineHeight = value }
        if let value = later.underline { underline = value }
        if let value = later.strikethrough { strikethrough = value }
    }
}

private extension ReaderStyleDecorationStyle {
    var isEmpty: Bool {
        backgroundColorHex == nil
            && backgroundGradient == nil
            && backgroundImage == nil
            && backgroundImageOffsetX == nil
            && backgroundImageOffsetY == nil
            && padding == nil
            && margin == nil
            && visualGap == nil
            && (borders?.isEmpty ?? true)
            && cornerRadius == nil
            && shadows.isEmpty
            && opacity == nil
    }

    mutating func mergeCascade(_ later: ReaderStyleDecorationStyle) {
        if let value = later.backgroundColorHex { backgroundColorHex = value }
        if let value = later.backgroundGradient { backgroundGradient = value }
        if let value = later.backgroundImage { backgroundImage = value }
        if let value = later.backgroundImageOffsetX { backgroundImageOffsetX = value }
        if let value = later.backgroundImageOffsetY { backgroundImageOffsetY = value }
        if let value = later.padding { padding = value }
        if let value = later.margin { margin = value }
        if let value = later.visualGap { visualGap = value }
        if let laterBorders = later.borders {
            var mergedBorders = borders ?? [:]
            for (edge, border) in laterBorders {
                mergedBorders[edge] = border
            }
            borders = mergedBorders
        }
        if let value = later.cornerRadius { cornerRadius = value }
        shadows.append(contentsOf: later.shadows)
        if let value = later.opacity { opacity = value }
    }
}
