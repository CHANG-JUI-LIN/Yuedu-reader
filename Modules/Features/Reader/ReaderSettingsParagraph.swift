import Foundation

/// The paragraph 閱讀設定's preview shows: the first one of the page being read when the settings
/// opened. Kept as its place in the chapter, not its words: the page's own first paragraph changes
/// as a setting lays the book out again, and 繁簡 changes the words but never their offsets.
struct ReaderSettingsParagraph: Equatable {
    let spineIndex: Int
    let range: NSRange

    /// More than the panel holds, few enough to be laid out at every step of a slider.
    static let maximumLength = 400

    /// The words at `range` of the chapter's `text`; nil where the chapter is not this long.
    func words(in text: String) -> String? {
        let source = text as NSString
        guard NSMaxRange(range) <= source.length else { return nil }
        let words = Self.trimmed(source.substring(with: source.rangeOfComposedCharacterSequences(for: range)))
        return words.isEmpty ? nil : words
    }

    /// The first of `paragraphs` that starts on `page` and has words, the chapter's title aside.
    /// On a page none starts on, what the page shows of the one running over it.
    static func first(on page: ReaderPageBookmarkRange, of text: String, paragraphs: [NSRange],
                      title: String) -> ReaderSettingsParagraph? {
        let source = text as NSString
        let end = min(page.endOffset ?? source.length, source.length)
        let title = trimmed(title)
        func paragraph(_ range: NSRange) -> ReaderSettingsParagraph? {
            guard range.location >= 0, range.length > 0, NSMaxRange(range) <= source.length else { return nil }
            let words = trimmed(source.substring(with: range))
            guard words.contains(where: \.isLetter), words != title else { return nil }
            return ReaderSettingsParagraph(
                spineIndex: page.spineIndex,
                range: NSRange(location: range.location, length: min(range.length, maximumLength)))
        }
        let ordered = paragraphs.sorted { $0.location < $1.location }
        let starting = ordered.lazy.filter { (page.startOffset..<max(page.startOffset, end)).contains($0.location) }
        if let first = starting.compactMap(paragraph).first { return first }
        guard let running = ordered.last(where: { $0.location < page.startOffset && NSMaxRange($0) > page.startOffset })
        else { return nil }
        return paragraph(NSRange(location: page.startOffset, length: NSMaxRange(running) - page.startOffset))
    }

    /// Without the indent the source typed, which the page takes out too, and pictures.
    private static func trimmed(_ words: String) -> String {
        words.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
