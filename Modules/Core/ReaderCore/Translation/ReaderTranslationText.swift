import CryptoKit
import Foundation

/// The paragraphs of a chapter as translation sees them.
///
/// The translator and the layout both cut the chapter with this, so a translation is always
/// found again by the text it was made from — not by an offset that a font change, a
/// replace rule or 繁簡轉換 would move.
enum ReaderTranslationText {
    struct Paragraph: Equatable, Sendable {
        /// The paragraph's text, without its line break.
        let range: NSRange
        /// The line break that ends it; nil for the last paragraph of the chapter.
        let terminator: NSRange?
        /// The text a translation is stored under: trimmed of indentation and attachments.
        let key: String
    }

    private static let terminators: Set<unichar> = [0x0A, 0x2028, 0x2029]
    /// Indentation, attachments (images, tables) and zero-width marks are not text to translate.
    private static let trimmed = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "\u{3000}\u{FFFC}\u{200B}\u{FEFF}"))

    /// Whether a UTF-16 unit is indentation, an attachment or a zero-width mark rather than text.
    static func isPadding(_ unit: unichar) -> Bool {
        Unicode.Scalar(unit).map(trimmed.contains) ?? false
    }

    static func paragraphs(in text: String) -> [Paragraph] {
        let string = text as NSString
        let length = string.length
        var result: [Paragraph] = []
        var start = 0
        while start < length {
            var end = start
            while end < length, !terminators.contains(string.character(at: end)) { end += 1 }
            let range = NSRange(location: start, length: end - start)
            if let key = key(string.substring(with: range)) {
                result.append(Paragraph(range: range, terminator: end < length ? NSRange(location: end, length: 1) : nil, key: key))
            }
            start = end + 1
        }
        return result
    }

    /// The text a paragraph's translation is stored under: trimmed of indentation, attachments
    /// and zero-width marks; nil for a paragraph with no letter in it, which is not translated.
    static func key(_ paragraph: String) -> String? {
        let key = paragraph.trimmingCharacters(in: trimmed)
        return key.unicodeScalars.contains(where: CharacterSet.letters.contains) ? key : nil
    }

    /// Where a translation is stored: a digest of the paragraph's text, so the store holds no
    /// book text of its own.
    static func storageKey(_ paragraphKey: String) -> String {
        SHA256.hash(data: Data(paragraphKey.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

/// Where the reader finds 整章翻譯's translations: by paragraph text (`ReaderTranslationText.paragraphs`)
/// while a chapter document is built, and all of a language's at once for a chapter the browser
/// engine lays out (`BrowserReaderTranslation`), which reads them off the main actor.
@MainActor
protocol ReaderTranslationSource: AnyObject {
    func translation(forParagraph key: String, language: AIAnswerLanguage) -> String?
    /// The book's translations into `language`, by `ReaderTranslationText.storageKey`.
    func translations(language: AIAnswerLanguage) -> [String: String]
}
