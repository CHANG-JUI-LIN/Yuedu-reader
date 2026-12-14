import Foundation

/// The key search results merge by (`SearchBook.makeKey`), and 搜索's 最近閱讀 keeps a book
/// read off the shelf under (`OffShelfReadRecords`): one book whatever its title's width and
/// spacing. Apart from `SearchBook` so the shelf builds where search is not ported.
enum SearchBookKey {
    /// Generate dedup key: normalize fullwidth/halfwidth, strip whitespace
    static func make(name: String, author: String) -> String {
        let n = normalize(name)
        let a = normalize(author)
        return "\(n)||||\(a)"
    }

    /// Normalize string: strip whitespace/punctuation, convert fullwidth to halfwidth
    static func normalize(_ s: String) -> String {
        s.lowercased()
            .applyingTransform(.fullwidthToHalfwidth, reverse: false)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
            ?? s.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
