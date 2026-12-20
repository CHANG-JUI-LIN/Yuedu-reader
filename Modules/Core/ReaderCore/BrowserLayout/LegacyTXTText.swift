import Foundation

/// The string the legacy engine laid a TXT chapter out in, rebuilt from the chapter as the
/// browser engine reads it (`TXTChapterHTML`), and where an offset in it lands in the browser
/// engine's text (PLAN 4-2).
///
/// The legacy builder (`TXTLazyAttributedStringBuilder`) made the chapter's title
/// (`ChapterTitleAttributedBuilder`, as for an online chapter), then each paragraph's text and a
/// line break; with 對話氣泡 on in horizontal text, a line break before each utterance of a
/// paragraph it split (`ReaderDialogueBubbleMarker`). Its text is the browser engine's: the
/// same 繁簡 and replace rules over the same chapter text, the same paragraphs, a ruby's base
/// without its reading, a note hidden. So the title (`LegacyOnlineText.titleUnits`) and those
/// line breaks are all the legacy string has more.
enum LegacyTXTText {
    /// The legacy string of the chapter the browser engine laid out from `titleHTML` and
    /// `paragraphs` (`TXTChapterHTML`) as `engineText` (`BrowserChapterLayout.sourceText`),
    /// under `settings`. `titleIsDesigned`: the title is a design of layers (`ChapterTitleArt.design`).
    static func rebuilt(titleHTML: String, paragraphs: [[RenderableNode]], engineText: String,
                        settings: ReaderRenderSettings, titleIsDesigned: Bool) throws -> LegacyText {
        var units = try LegacyOnlineText.titleUnits(titleHTML: titleHTML, style: settings.chapterTitleStyle)
        if !units.contains(.bodyStart) { units.append(.bodyStart) }
        for paragraph in paragraphs {
            units += TXTChapterHTML.bodyText([paragraph]).utf16.map(LegacyText.Unit.text)
            units.append(.legacy("\n"))
        }
        let engine = Array(engineText.utf16)
        var aligned = LegacyText.Alignment(engine: engine, units: units)
        try aligned.run()
        var cells = aligned.cells
        // The builder planned the bubbles over its whole string, the title's lines included
        // unless they were a design's, which no bubble splits (`ReaderDialogueBubbleMarker`).
        LegacyText.insertDialogueBubbleBreaks(into: &cells, from: titleIsDesigned ? aligned.bodyStart : 0,
                                              settings: settings, curlsQuotes: false)
        return LegacyText(cells: cells, engineLength: engine.count, divergences: aligned.divergences)
    }
}
