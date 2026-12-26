import Foundation

/// Markup to plain text for whole-book work.
enum ChapterPlainText {
    /// Keeps paragraph breaks. Dialogue attribution is read one paragraph at a time, so
    /// collapsing them the way `displayText` does by default erases every speaker.
    static func fromHTML(_ html: String) -> String {
        // Tag stripping alone leaves the *contents* of script and style elements behind as
        // prose, and EPUB chapters routinely carry an inline stylesheet.
        var stripped = html.replacingOccurrences(
            of: #"(?is)<(script|style)\b[^>]*>.*?</\1>"#,
            with: "",
            options: .regularExpression
        )
        // A ruby's reading, and the brackets around it, are drawn over its base: left in, they
        // stand between the words of the sentence. `</rt>` may be omitted, so a reading ends at
        // the next tag of the ruby. XHTML's empty `<rt/>` has no reading to take out.
        if stripped.range(of: "<rt", options: .caseInsensitive) != nil {
            stripped = stripped.replacingOccurrences(
                of: #"(?is)<(?:rt|rp)\b(?:[^>]*[^/>])?>.*?(?=</?(?:rt|rp|rb|rtc|ruby)\b)"#,
                with: "",
                options: .regularExpression
            )
        }
        return ReaderHTMLUtilities.displayText(
            fromHTMLFragment: stripped,
            preservingLineBreaks: true
        )
    }
}
