import Foundation
import YueduCoreText
import YueduCoreTextTypography

/// 整章翻譯 on the browser engine.
///
/// The package offers a chapter's units of text (`BrowserTextUnit`: a paragraph, a line a
/// `<br>` ends, a piece of a split paragraph) and lays each translation found for one out with
/// it (`BrowserLayoutConfig.textSupplements`), taking no character of the chapter's source
/// text: positions, bookmarks, highlights and speech stay where they are. The translation
/// service is handed the same units, one per line (`serviceText`), so what it translates is
/// what is looked up here.
struct BrowserReaderTranslation: Sendable {
    let mode: ReaderTranslationPresentation.Mode
    let language: AIAnswerLanguage
    /// The book's translations into `language`, by `ReaderTranslationText.storageKey`.
    let translations: [String: String]

    /// The text a unit's translation is stored under; nil for a unit with no letter in it.
    ///
    /// The legacy engine cut an EPUB chapter's text after curling its straight quotes and
    /// turning its no-break spaces into spaces, so a unit is keyed that way too, and the
    /// translations made there are found again. A line or paragraph separator inside a unit
    /// (U+2028, U+2029: the package cuts units at line feeds only) is a space: the service
    /// cuts its text at them (`serviceText`), and would store the unit's translation under
    /// keys of its parts that the unit never looks up.
    static func key(of unit: BrowserTextUnit) -> String? {
        let text = CJKTypographyProcessor.normalizeEnglishPunctuation(unit.text)
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\u{2028}", with: " ")
            .replacingOccurrences(of: "\u{2029}", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
        return ReaderTranslationText.key(text)
    }

    /// What to lay out with each unit: its translation, after it (對照) or in its place
    /// (只顯示譯文), in the translation's language, and in a bubble of its own beside a bubble.
    func supplements(_ units: [BrowserTextUnit]) -> [BrowserTextSupplement] {
        guard mode != .off, !translations.isEmpty else { return [] }
        return units.enumerated().compactMap { index, unit in
            guard let key = Self.key(of: unit),
                  let text = translations[ReaderTranslationText.storageKey(key)] else { return nil }
            return BrowserTextSupplement(
                unit: index, text: text, placement: mode == .translationOnly ? .replace : .after,
                language: language.rawValue, decoration: unit.decoration)
        }
    }

    /// The text the translation service cuts into paragraphs (`ReaderTranslationText.paragraphs(in:)`):
    /// each unit's key on a line of its own, and where in it a reader at `readingOffset` of the
    /// chapter's source text is — the start of the line of the unit they are in or next reach.
    /// Nil when no unit has text to translate: a chapter laid out without translation on has
    /// no units, and the one laid out once it is turned on is sent instead.
    static func serviceText(_ units: [BrowserTextUnit], readingOffset: Int) -> (text: String, readingOffset: Int)? {
        var lines: [String] = []
        var offset: Int?
        var length = 0
        for unit in units {
            guard let key = key(of: unit) else { continue }
            if offset == nil, NSMaxRange(unit.sourceRange) >= readingOffset { offset = length }
            lines.append(key)
            length += (key as NSString).length + 1
        }
        guard !lines.isEmpty else { return nil }
        return (lines.joined(separator: "\n"), offset ?? 0)
    }
}
