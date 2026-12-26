import Foundation

/// The few paragraphs of the open book that 閱讀設定's preview shows: from the middle of the
/// chapter nearest the middle of the book that has prose to show. The same book gives the same
/// paragraphs wherever its reader is.
enum ReaderSettingsPassage {
    /// Enough to fill the panel, few enough to be laid out at every step of a slider.
    static let maximumLength = 400
    /// Less text than this is a part's title or a page of pictures, not prose.
    private static let proseLength = 100

    /// `load` gives a chapter's text, or nil where it has none or is not downloaded. A book with
    /// no chapter of prose gives the longest text it has; nil when it has none at all. Runs on the
    /// caller's actor.
    static func find(chapterCount: Int, isolation: isolated (any Actor)? = #isolation,
                     load: (Int) async -> String?) async -> String? {
        var longest: String?
        for index in chaptersFromTheMiddle(chapterCount) {
            if Task.isCancelled { return nil }
            guard let text = await load(index), let passage = passage(in: text) else { continue }
            if passage.count >= proseLength { return passage }
            if passage.count > longest?.count ?? 0 { longest = passage }
        }
        return longest
    }

    /// The middle chapter, then its neighbours outwards, the later of two first.
    static func chaptersFromTheMiddle(_ count: Int) -> [Int] {
        guard count > 0 else { return [] }
        let middle = count / 2
        return [middle] + (1...count).flatMap { [middle + $0, middle - $0] }.filter { (0..<count).contains($0) }
    }

    /// The paragraphs from the middle of `text` on, one to a line. They start at a short one
    /// where there is one close by, so that the gap between two paragraphs is in the panel.
    static func passage(in text: String) -> String? {
        let paragraphs = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter(isProse)
        guard !paragraphs.isEmpty else { return nil }
        let middle = paragraphs.count / 2
        let start = (middle..<min(middle + 20, paragraphs.count - 1))
            .first { (10...60).contains(paragraphs[$0].count) } ?? middle
        var passage: [String] = []
        var room = maximumLength
        for paragraph in paragraphs[start...] where room > 0 {
            passage.append(String(paragraph.prefix(room)))
            room -= paragraph.count
        }
        return passage.joined(separator: "\n")
    }

    /// Words, rather than a row of asterisks, a picture's markup or an address.
    private static func isProse(_ paragraph: String) -> Bool {
        paragraph.contains(where: \.isLetter) && !paragraph.contains("<") && !paragraph.contains("://")
    }
}
