import Foundation
import YueduCoreText
import YueduCoreTextTypography

/// The string the legacy engine laid a Markdown section out in, rebuilt from the section's
/// blocks, and where an offset in it lands in the browser engine's text (PLAN 4-1).
///
/// Every reading position, bookmark and highlight the legacy engine saved in a Markdown book
/// counts UTF-16 units of the string `MarkdownAttributedStringBuilder` rendered through
/// `NodeAttributedStringRenderer`. Beside the blocks' text that string held:
/// - a line break after every block, the title's included;
/// - a line for 上距 above a level-1 title, and no level-1 title at all with 顯示標題 off;
/// - each list item's marker (`•`, `1.`) and a thin space;
/// - curled quotes where the source has straight ones;
/// - with 對話氣泡 on in horizontal text, a line break before each utterance of a paragraph
///   but its first.
/// The rest is the same text: the blocks `MarkdownRenderableNodeConverter` makes of the section,
/// the replace rules run over each block's text, then 繁簡 (`MarkdownChapterHTML` writes the
/// browser engine's chapter from the same blocks). Runs of spaces the engine's CSS collapses
/// stay in the legacy string as its own.
enum LegacyMarkdownText {
    /// The legacy string of `section`, which the browser engine laid out with `rules` as
    /// `engineText` (`BrowserChapterLayout.sourceText`), under `settings`.
    static func rebuilt(section: MarkdownSection, rules: [ReplaceRule], engineText: String,
                        settings: ReaderRenderSettings) throws -> LegacyText {
        var walk = Walk(settings: settings)
        walk.title(of: section)
        for node in MarkdownRenderableNodeConverter.convertBody(section.body, rules: rules) {
            walk.block(node)
        }
        let engine = Array(engineText.utf16)
        var aligned = LegacyText.Alignment(engine: engine, units: walk.units)
        try aligned.run()
        // The renderer curled the quotes of its whole string (`CJKTypographyProcessor.apply`),
        // after the walk's text lined up with the engine's straight ones: one for one.
        let curled = curled(aligned.cells)
        return LegacyText.rebuilt(settings: settings) { breaksDialogue in
            var cells = curled
            // The renderer planned the bubbles over the whole string, the title's line included.
            if breaksDialogue {
                LegacyText.insertDialogueBubbleBreaks(into: &cells, from: 0, style: settings.dialogueBubbleStyle,
                                                      curlsQuotes: true)
            }
            return LegacyText(cells: cells, engineLength: engine.count, divergences: aligned.divergences)
        }
    }

    private static func curled(_ cells: [LegacyText.Cell]) -> [LegacyText.Cell] {
        let units = cells.map(\.unit)
        let curled = Array(CJKTypographyProcessor.normalizeEnglishPunctuation(
            String(utf16CodeUnits: units, count: units.count)).utf16)
        // A quote is one unit either way; anything else is copied as it is.
        guard curled.count == cells.count else {
            AppLogger.render("[LegacyText] Markdown quotes not curled: lengths differ",
                             context: ["cells": cells.count, "curled": curled.count])
            return cells
        }
        return zip(cells, curled).map { LegacyText.Cell(unit: $1, engine: $0.engine) }
    }
}

// MARK: - Walking the section

/// The section's blocks as `NodeAttributedStringRenderer` rendered them: their text, in order,
/// with the characters only the legacy string held between.
private struct Walk {
    let settings: ReaderRenderSettings
    private(set) var units: [LegacyText.Unit] = []

    init(settings: ReaderRenderSettings) {
        self.settings = settings
    }

    /// The section's title, as `MarkdownRenderableNodeConverter.convert(section:)` made it a
    /// heading of its own level.
    mutating func title(of section: MarkdownSection) {
        guard !section.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        heading([.text(section.title)], level: max(1, min(section.headingLevel ?? 1, 6)))
    }

    mutating func block(_ node: RenderableNode) {
        switch node {
        case .paragraph(let children, _), .block(_, let children, _):
            inline(children)
            endLine()
        case .heading(let children, let level, _):
            heading(children, level: level)
        case .blockquote(let children):
            // Each block in it ends its own line; the quote adds none.
            for child in children { block(child) }
        case .listItem(let children, let bullet):
            units.append(.legacy(bullet + "\u{2009}"))
            inline(children)
            endLine()
        case .horizontalRule:
            units.append(.legacy("\n"))
        default:
            inline([node])
            endLine()
        }
    }

    /// A heading as the renderer set one: a level-1 heading is the chapter title, hidden with
    /// 顯示標題 off and below a line for 上距.
    private mutating func heading(_ children: [RenderableNode], level: Int) {
        if level == 1 {
            guard settings.chapterTitleStyle.visible else { return }
            if settings.chapterTitleStyle.topSpacing > 0 { units.append(.legacy("\n")) }
        }
        inline(children)
        endLine()
    }

    private mutating func inline(_ nodes: [RenderableNode]) {
        for node in nodes {
            switch node {
            case .text(let text):
                units += text.converted(to: settings.textConversion).utf16.map(LegacyText.Unit.text)
            case .inline(_, let children, _), .anchor(_, let children):
                inline(children)
            default:
                continue
            }
        }
    }

    private mutating func endLine() {
        units.append(.legacy("\n"))
    }
}
