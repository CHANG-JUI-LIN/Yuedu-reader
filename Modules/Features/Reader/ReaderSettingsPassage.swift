import Foundation

/// The paragraphs 閱讀設定's preview shows: from the first one of the page being read when the
/// settings opened, on into the chapter. Kept as their places in the chapter, not their words: the
/// page's own first paragraph changes as a setting lays the book out again, and 繁簡 changes the
/// words but never their offsets.
struct ReaderSettingsPassage: Equatable {
    let spineIndex: Int
    /// The paragraphs with words, in order, the chapter's title aside.
    let paragraphs: [NSRange]
    /// Where the preview may begin: at the page's first paragraph, then further and further back,
    /// for the end of a chapter, where what is left of it does not fill the panel.
    let openings: [Int]

    /// More than the panel holds at any but the smallest sizes on the widest sheet, few enough to
    /// be laid out at every step of a slider.
    static let maximumLength = 1200
    /// More paragraphs than the panel has lines.
    private static let maximumOpenings = 20

    /// The words from each of `openings`, a paragraph to a line; nil where the chapter's `text`
    /// is not this long.
    func words(in text: String) -> [String]? {
        let source = text as NSString
        guard let last = paragraphs.last, NSMaxRange(last) <= source.length else { return nil }
        let words = openings.map { opening in
            let shown = NSRange(location: opening, length: Self.maximumLength)
            return paragraphs.compactMap { paragraph -> String? in
                let part = NSIntersectionRange(paragraph, shown)
                guard part.length > 0 else { return nil }
                let words = Self.trimmed(source.substring(with: source.rangeOfComposedCharacterSequences(for: part)))
                return words.isEmpty ? nil : words
            }.joined(separator: "\n")
        }
        return words.first?.isEmpty == false ? words : nil
    }

    /// From the first of `paragraphs` that starts on `page` and has words. On a page none starts
    /// on, from what the page shows of the one running over it.
    static func starting(on page: ReaderPageBookmarkRange, of text: String, paragraphs: [NSRange],
                         title: String) -> ReaderSettingsPassage? {
        let source = text as NSString
        let end = min(page.endOffset ?? source.length, source.length)
        let title = trimmed(title)
        func hasWords(_ range: NSRange) -> Bool {
            guard range.location >= 0, range.length > 0, NSMaxRange(range) <= source.length else { return false }
            let words = trimmed(source.substring(with: range))
            return words.contains(where: \.isLetter) && words != title
        }
        let ordered = paragraphs.sorted { $0.location < $1.location }
        let first: Int
        var openings: [Int]
        if let starting = ordered.firstIndex(where: {
            $0.location >= page.startOffset && $0.location < end && hasWords($0)
        }) {
            first = starting
            openings = [ordered[starting].location]
        } else if let running = ordered.lastIndex(where: {
            $0.location < page.startOffset && NSMaxRange($0) > page.startOffset
        }), hasWords(NSRange(location: page.startOffset, length: NSMaxRange(ordered[running]) - page.startOffset)),
            hasWords(ordered[running]) {
            first = running
            openings = [page.startOffset, ordered[running].location]
        } else {
            return nil
        }

        let limit = openings[0] + maximumLength
        var shown = ordered[first...].prefix { $0.location < limit }.filter(hasWords)
        guard let last = shown.last, NSMaxRange(last) < limit else {
            return ReaderSettingsPassage(spineIndex: page.spineIndex, paragraphs: shown, openings: [openings[0]])
        }
        for paragraph in ordered[..<first].reversed() {
            guard openings.count < maximumOpenings, NSMaxRange(last) - paragraph.location <= maximumLength else { break }
            guard hasWords(paragraph) else { continue }
            shown.insert(paragraph, at: 0)
            openings.append(paragraph.location)
        }
        return ReaderSettingsPassage(spineIndex: page.spineIndex, paragraphs: shown, openings: openings)
    }

    /// Without the indent the source typed, which the page takes out too, and pictures.
    private static func trimmed(_ words: String) -> String {
        words.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
