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
        return LegacyText.rebuilt(settings: settings) { breaksDialogue in
            var cells = aligned.cells
            // The builder planned the bubbles over its whole string, the title's lines included
            // unless they were a design's, which no bubble splits (`ReaderDialogueBubbleMarker`).
            if breaksDialogue {
                LegacyText.insertDialogueBubbleBreaks(into: &cells, from: titleIsDesigned ? aligned.bodyStart : 0,
                                                      style: settings.dialogueBubbleStyle, curlsQuotes: false)
            }
            return LegacyText(cells: cells, engineLength: engine.count, divergences: aligned.divergences)
        }
    }

    /// The string of chapter `index` of `chapters` as a TXT re-split read the places it moved in
    /// (`TXTReaderIndexMigrationService`), under `settings` and `rules`; nil for a chapter there
    /// is not. That re-split read them through a legacy builder of its own, which no reader ever
    /// sized: its title was composed 1pt wide, which changes none of its characters, and its
    /// 對話氣泡 pass, which plans against the column, did nothing. So the string is the title's
    /// (`LegacyOnlineText.titleUnits`) and each paragraph's text and a line break.
    /// `parsesAozoraMarkup`: the chapter read 青空文庫 markup, as every index since v7 has; v5
    /// and v6 showed the markup as text.
    @MainActor
    static func unsizedString(_ index: Int, of chapters: TXTBookChapters, parsesAozoraMarkup: Bool,
                              settings: ReaderRenderSettings, rules: [ReplaceRule]) async throws -> String? {
        guard let body = chapters.text(at: index, conversion: settings.textConversion, rules: rules) else { return nil }
        let title = try await TXTChapterHTML.title(chapters.title(at: index), settings: settings)
        var units: [UInt16] = []
        for unit in try LegacyOnlineText.titleUnits(titleHTML: title.html, style: settings.chapterTitleStyle) {
            switch unit {
            case .text(let character): units.append(character)
            case .picture: units.append(0xFFFC)
            case .legacy(let string): units += string.utf16
            case .bodyStart: break
            }
        }
        let paragraphs = parsesAozoraMarkup
            ? TXTChapterHTML.paragraphs(of: body).map { TXTChapterHTML.bodyText([$0]) }
            : TXTChapterParser.paragraphsForChapterContent(body).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        for paragraph in paragraphs { units += paragraph.utf16; units.append(0x0A) }
        return String(decoding: units, as: UTF16.self)
    }
}
