import CoreGraphics
import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreText
import YueduCoreTextTypography

/// 對話氣泡 on the browser engine: the chapter's paragraphs split as
/// `ReaderDialogueBubblePlanner` plans them (`BrowserLayoutConfig.paragraphSegmenter`).
///
/// Each utterance is a piece of its paragraph laid out as a block of its own: as wide as its
/// text up to the bubble's width, on its side of the column, its padding the room the skin,
/// the name, the avatar and the tail take. The engine paints nothing for it; the drawer paints
/// the bubble in its box (`ReaderDialogueBubbleRenderer.draw(_:borderBox:position:context:)`).
/// The chapter's text is untouched: reading positions, selection, search and speech read it as
/// written, where the legacy engine inserted paragraph breaks into its string.
///
/// Horizontal writing only, as on the legacy engine.
enum ReaderDialogueBubbleSegmenter {
    /// The `font-family` that names a bubble's own font, its PostScript name after it: the
    /// configuration's font resolver gives it before the reader's body font, which would
    /// otherwise stand in for every family.
    static let fontFamilyPrefix = "yd-dialogue-bubble:"

    /// Headings are titles, never speech.
    private static let headingTags: Set<String> = ["h1", "h2", "h3", "h4", "h5", "h6"]

    static func segmenter(style: ReaderDialogueBubbleStyle, columnWidth: CGFloat, bodyFontSize: CGFloat)
        -> (([BrowserParagraph]) -> [BrowserParagraphSegmentation])? {
        guard style.isEnabled, columnWidth.isFinite, columnWidth > 0, bodyFontSize.isFinite, bodyFontSize > 0 else {
            return nil
        }
        return { segment($0, style: style, columnWidth: columnWidth, bodyFontSize: bodyFontSize) }
    }

    /// One stretch of a paragraph's text: a bubble, or narration (`bubble` nil).
    private struct Part {
        var range: NSRange
        var bubble: (side: ReaderDialogueBubbleSide, look: ReaderDialogueBubblePlanner.Bubble)?
    }

    static func segment(_ paragraphs: [BrowserParagraph], style: ReaderDialogueBubbleStyle, columnWidth: CGFloat,
                        bodyFontSize: CGFloat) -> [BrowserParagraphSegmentation] {
        var planner = ReaderDialogueBubblePlanner(style: style)
        var result: [BrowserParagraphSegmentation] = []
        for (index, paragraph) in paragraphs.enumerated() where !headingTags.contains(paragraph.tag) {
            // Speech is found in the text with its straight quotes curled, as the legacy engine
            // found it: `DialogueHighlighter` knows curly quotes only, and that engine curled a
            // chapter's quotes before it planned bubbles. Curling keeps every UTF-16 offset, so
            // the plan's ranges are the paragraph's own.
            let ns = CJKTypographyProcessor.normalizeEnglishPunctuation(paragraph.text) as NSString
            let dialogueRanges = DialogueHighlighter.dialogueRanges(in: ns)
            guard !dialogueRanges.isEmpty else { continue }
            var parts: [Part] = []
            var hidden: [NSRange] = []
            // A forced line break (`<br>`) ends a paragraph for the plan, as it does on the
            // legacy engine.
            var lines: [NSRange] = []
            ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length),
                                   options: [.byParagraphs, .substringNotRequired]) { _, line, _, _ in
                if line.length > 0 { lines.append(line) }
            }
            for line in lines {
                guard let segments = planner.plan(paragraph: line, dialogueRanges: dialogueRanges, in: ns) else {
                    continue
                }
                for (offset, segment) in segments.enumerated() {
                    guard let side = segment.side else {
                        if offset > 0, segments[offset - 1].side != nil {
                            hidden += ReaderDialogueBubblePlanner.leadingConnectives(of: segment.range, in: ns)
                        }
                        parts.append(Part(range: segment.range))
                        continue
                    }
                    let look = ReaderDialogueBubblePlanner.bubble(
                        side: side, speaker: segment.speaker, index: segment.index,
                        text: ns.substring(with: segment.range), style: style,
                        columnWidth: columnWidth, bodyFontSize: bodyFontSize)
                    parts.append(Part(range: segment.range, bubble: (side, look)))
                    if style.removesQuotes {
                        hidden += ReaderDialogueBubblePlanner.quoteMarks(in: segment.range, of: ns)
                    }
                }
            }
            guard parts.contains(where: { $0.bubble != nil }) else { continue }
            let covering = cover(ns, with: parts, hidden: &hidden)
            let start = paragraph.sourceRange.location
            result.append(BrowserParagraphSegmentation(
                paragraph: index,
                pieces: covering.map { piece($0, offset: start, style: style, bodyFontSize: bodyFontSize) },
                hiddenRanges: hidden.map { NSRange(location: start + $0.location, length: $0.length) }))
        }
        return result
    }

    /// `parts` grown to cover the paragraph, one after another, as the engine's pieces must.
    ///
    /// What the plan left out is narration of its own when it holds text (a line with no
    /// speech), and otherwise blank: white space and the forced breaks between lines. Blank
    /// text joins the part before it, hidden when that part is a bubble (an ideographic space
    /// would widen it), its breaks kept: a break that ends a block starts no line. Blank text
    /// before every part leads the first one, unless it breaks a line, which then stays a
    /// line of its own, as it showed.
    private static func cover(_ ns: NSString, with parts: [Part], hidden: inout [NSRange]) -> [Part] {
        var result: [Part] = []
        var cursor = 0
        func isBlank(_ range: NSRange) -> Bool {
            ns.substring(with: range).allSatisfy { $0.isWhitespace || $0.isNewline }
        }
        func isBreak(_ unit: unichar) -> Bool { unit == 0x0A || unit == 0x0D || unit == 0x2028 || unit == 0x2029 }
        func place(_ gap: NSRange, before next: Part?) {
            guard gap.length > 0 else { return }
            if !isBlank(gap) {
                result.append(Part(range: gap))
            } else if let last = result.indices.last {
                if result[last].bubble != nil {
                    for index in gap.location..<NSMaxRange(gap) where !isBreak(ns.character(at: index)) {
                        hidden.append(NSRange(location: index, length: 1))
                    }
                }
                result[last].range.length += gap.length
            } else if (gap.location..<NSMaxRange(gap)).contains(where: { isBreak(ns.character(at: $0)) }) || next == nil {
                result.append(Part(range: gap))
            } else {
                pendingLead = gap
            }
        }
        var pendingLead: NSRange?
        for part in parts {
            place(NSRange(location: cursor, length: part.range.location - cursor), before: part)
            var part = part
            if let lead = pendingLead {
                part.range = NSRange(location: lead.location, length: NSMaxRange(part.range) - lead.location)
                pendingLead = nil
            }
            result.append(part)
            cursor = NSMaxRange(part.range)
        }
        place(NSRange(location: cursor, length: ns.length - cursor), before: nil)
        // Narration on either side of a forced break is one piece, as it was one block.
        var merged: [Part] = []
        for part in result {
            if let last = merged.last, last.bubble == nil, part.bubble == nil {
                merged[merged.count - 1].range.length += part.range.length
            } else {
                merged.append(part)
            }
        }
        return merged
    }

    private static func piece(_ part: Part, offset: Int, style: ReaderDialogueBubbleStyle,
                              bodyFontSize: CGFloat) -> BrowserParagraphPiece {
        let range = NSRange(location: offset + part.range.location, length: part.range.length)
        guard let (side, look) = part.bubble else { return BrowserParagraphPiece(sourceRange: range) }
        let paint = ReaderDialogueBubblePaint(side: side, sideStyle: look.sideStyle, metrics: look.metrics,
                                              lineHeight: lineHeight(of: look, bodyFontSize: bodyFontSize))
        return BrowserParagraphPiece(
            sourceRange: range,
            boxDeclarations: boxDeclarations(side: side, look: look, style: style),
            textDeclarations: textDeclarations(look.sideStyle, bodyFontSize: bodyFontSize),
            shrinksToFit: true,
            decoration: BrowserHostDecoration(paint, inkOutset: paint.inkOutset))
    }

    /// The bubble's box: on its side of its paragraph's width `sideInsetRatio` in from the
    /// edge, its text at most `maxWidthRatio` of it less the padding — percentages, as the
    /// paragraph's width is its own (a blockquote's, the body's less its margins). Its padding
    /// is the legacy engine's indents and paragraph spacing: the bubble's own padding, and
    /// beside it on its side the avatar, the tail and an outside sticker; the name above it.
    static func boxDeclarations(side: ReaderDialogueBubbleSide, look: ReaderDialogueBubblePlanner.Bubble,
                                style: ReaderDialogueBubbleStyle) -> String {
        let metrics = look.metrics
        let near = metrics.nearTextInset - metrics.sideInset
        let padding = metrics.horizontalPadding
        let inset = ReaderStyleSheet.number(style.sideInsetRatio * 100) + "%"
        let alignment = look.sideStyle.textAlignment ?? (side == .left ? .left : .right)
        return [
            "margin-top: \(ReaderStyleSheet.number(metrics.spacing))px",
            "margin-bottom: \(ReaderStyleSheet.number(metrics.spacing))px",
            "margin-left: \(side == .left ? inset : "auto")",
            "margin-right: \(side == .left ? "auto" : inset)",
            "padding-top: \(ReaderStyleSheet.number(metrics.nameHeight + metrics.verticalPadding))px",
            "padding-bottom: \(ReaderStyleSheet.number(metrics.verticalPadding))px",
            "padding-left: \(ReaderStyleSheet.number(side == .left ? near : padding))px",
            "padding-right: \(ReaderStyleSheet.number(side == .left ? padding : near))px",
            "max-width: calc(\(ReaderStyleSheet.number(style.maxWidthRatio * 100))% - "
                + "\(ReaderStyleSheet.number(2 * padding))px)",
            "text-align: \(alignment.rawValue)",
            "text-indent: 0",
        ].joined(separator: "; ")
    }

    /// The bubble's typography, resolved against the reading font size so the bubble still
    /// tracks 字級.
    static func textDeclarations(_ sideStyle: ReaderDialogueBubbleSideStyle, bodyFontSize: CGFloat) -> String {
        var declarations: [String] = []
        if let textHex = sideStyle.textHex {
            declarations.append(String(format: "color: #%06X", textHex))
        }
        let size = bodyFontSize * CGFloat(sideStyle.fontSizeMultiplier)
        if sideStyle.fontPostScriptName != nil || sideStyle.fontSizeMultiplier != 1 || sideStyle.fontWeight != nil {
            declarations.append("font-size: \(ReaderStyleSheet.number(size))px")
            if let name = sideStyle.fontPostScriptName {
                declarations.append("font-family: \"\(fontFamilyPrefix)\(name)\"")
            }
            if let weight = sideStyle.fontWeight {
                declarations.append("font-weight: \(weight)")
            }
        }
        if sideStyle.letterSpacingEm != 0 {
            declarations.append("letter-spacing: \(ReaderStyleSheet.number(size * CGFloat(sideStyle.letterSpacingEm)))px")
        }
        return declarations.joined(separator: "; ")
    }

    /// A bubble's own font, named by `fontFamilyPrefix`; nil for any other family. A face that
    /// is not installed falls back to the body font, as on the legacy engine.
    static func font(families: [String], weight: Int, size: CGFloat) -> PlatformFont? {
        guard let family = families.first, family.hasPrefix(fontFamilyPrefix) else { return nil }
        return PlatformFont(name: String(family.dropFirst(fontFamilyPrefix.count)), size: size)
            ?? UserReaderFontResolver.bodyFont(size: size, isBold: weight >= 600)
    }

    /// One line of the bubble's text, glyph top to bottom: what a skin's artwork is drawn
    /// against, as on the legacy engine.
    private static func lineHeight(of look: ReaderDialogueBubblePlanner.Bubble, bodyFontSize: CGFloat) -> CGFloat {
        let size = bodyFontSize * CGFloat(look.sideStyle.fontSizeMultiplier)
        let font = look.sideStyle.fontPostScriptName.flatMap { PlatformFont(name: $0, size: size) }
            ?? UserReaderFontResolver.bodyFont(size: size, isBold: (look.sideStyle.fontWeight ?? 400) >= 600)
        return font.ascender - font.descender
    }
}

/// What a bubble piece hands the drawer (`BrowserHostDecoration.value`).
struct ReaderDialogueBubblePaint: Hashable, Sendable {
    let side: ReaderDialogueBubbleSide
    let sideStyle: ReaderDialogueBubbleSideStyle
    let metrics: ReaderDialogueBubbleMetrics
    /// One line of the bubble's text: what a skin's artwork is drawn against.
    let lineHeight: CGFloat

    /// The room beside the skin on its own side: the avatar, the tail, an outside sticker.
    var nearRoom: CGFloat { metrics.nearTextInset - metrics.sideInset - metrics.horizontalPadding }

    /// How far past the piece's box the bubble may paint: a sticker on a corner, an avatar
    /// taller than a one-line bubble, the tail's lip.
    var inkOutset: CGFloat {
        let sticker = metrics.decoration.map { $0.size + abs($0.offsetX) + abs($0.offsetY) + abs($0.jitter) } ?? 0
        let avatar = metrics.avatar.map { $0.size + abs($0.offsetY) } ?? 0
        let tail = metrics.tail.map { $0.height + metrics.bodyFontSize } ?? 0
        return max(sticker, avatar, tail)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(side)
        hasher.combine(sideStyle.fillHex)
        hasher.combine(metrics.columnWidth)
        hasher.combine(lineHeight)
    }
}
