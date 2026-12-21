import Foundation

/// Markup to plain text for whole-book work.
enum ChapterPlainText {
    /// Keeps paragraph breaks. Dialogue attribution is read one paragraph at a time, so
    /// collapsing them the way `displayText` does by default erases every speaker.
    static func fromHTML(_ html: String) -> String {
        // Tag stripping alone leaves the *contents* of script and style elements behind as
        // prose, and EPUB chapters routinely carry an inline stylesheet.
        let stripped = html.replacingOccurrences(
            of: #"(?is)<(script|style)\b[^>]*>.*?</\1>"#,
            with: "",
            options: .regularExpression
        )
        return ReaderHTMLUtilities.displayText(
            fromHTMLFragment: stripped,
            preservingLineBreaks: true
        )
    }
}
