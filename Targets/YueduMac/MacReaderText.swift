import AppKit
import YueduCoreText

/// A run of a chapter's text: what the reader selected, or a search result found on the page.
/// `range` counts in the chapter's laid-out text, as reading positions do.
struct MacReaderTextRange: Equatable {
    let spineIndex: Int
    let range: NSRange

    var start: CoreTextReadingPosition { CoreTextReadingPosition(spineIndex: spineIndex, charOffset: range.location) }
}

/// The chapter the pages shown are from: a spread never crosses into another
/// (`ReaderSpreadPairing`), so a selection reaches from one page to the facing one.
struct MacReaderChapterText {
    let spineIndex: Int
    let text: NSString
    /// Each paragraph of `text`, which holds nothing between them.
    let paragraphs: [NSRange]

    /// `range` as text to paste: a line for each paragraph it runs into, and nothing for a picture.
    func copied(_ range: NSRange) -> String {
        let range = NSIntersectionRange(range, NSRange(location: 0, length: text.length))
        var cuts = paragraphs.map(\.location).filter { $0 > range.location && $0 < NSMaxRange(range) }
        cuts.append(NSMaxRange(range))
        var start = range.location
        var lines: [String] = []
        for cut in cuts {
            lines.append(text.substring(with: NSRange(location: start, length: cut - start)))
            start = cut
        }
        return ReaderBookmarkExcerpt.plain(lines.joined(separator: "\n"))
    }

    /// The text of a page, or of two facing ones.
    func text(in page: ReaderPageBookmarkRange) -> String {
        let end = min(page.endOffset ?? text.length, text.length)
        guard page.startOffset < end else { return "" }
        return text.substring(with: NSRange(location: page.startOffset, length: end - page.startOffset))
    }

    /// The word at `offset`, as macOS finds one for a double-click.
    func word(at offset: Int) -> NSRange {
        let paragraph = paragraphs.first { NSLocationInRange(offset, $0) } ?? text.paragraphRange(for: NSRange(location: offset, length: 0))
        let word = NSAttributedString(string: text.substring(with: paragraph)).doubleClick(at: offset - paragraph.location)
        return NSRange(location: paragraph.location + word.location, length: word.length)
    }
}

// MARK: - Text on the pages shown

/// Points and rects are in the area the pages were laid out for (`MacPageArrangement.viewport`).
extension MacReaderSpread {
    /// The page at reading-order `index`, when it holds text, and where it sits.
    private func textPage(_ index: Int) -> (list: DisplayList, frame: CGRect)? {
        guard case .page(let list, _) = pages[index].content else { return nil }
        return (list, arrangement.frame(ofPage: index, readsRightToLeft: readsRightToLeft))
    }

    /// The text page nearest to `point`: a drag past a page's edge goes on along that edge.
    private func textPage(nearest point: CGPoint) -> (list: DisplayList, frame: CGRect)? {
        pages.indices.compactMap(textPage).min { distance(from: point, to: $0.frame) < distance(from: point, to: $1.frame) }
    }

    private func distance(from point: CGPoint, to frame: CGRect) -> CGFloat {
        max(frame.minX - point.x, 0, point.x - frame.maxX)
    }

    /// Whether any of `text` is on the pages shown.
    func shows(_ text: MacReaderTextRange) -> Bool {
        chapter?.spineIndex == text.spineIndex && !rects(of: text.range).isEmpty
    }

    /// Where `range` of the chapter is drawn on the pages shown, line by line.
    func rects(of range: NSRange) -> [CGRect] {
        pages.indices.compactMap(textPage).flatMap { page in
            BrowserTextGeometry.rects(in: page.list, range: range).map { $0.offsetBy(dx: page.frame.minX, dy: page.frame.minY) }
        }
    }

    /// The character drawn at `point`; nil off the text.
    func character(at point: CGPoint) -> NSRange? {
        guard let chapter, let page = textPage(nearest: point) else { return nil }
        let inPage = CGPoint(x: point.x - page.frame.minX, y: point.y - page.frame.minY)
        guard let range = BrowserTextGeometry.range(at: inPage, in: page.list, source: chapter.text),
              BrowserTextGeometry.rects(in: page.list, range: range).contains(where: { $0.contains(inPage) }) else { return nil }
        return range
    }

    /// The place between two characters nearest to `point`, where a selection starts or ends.
    func caret(nearest point: CGPoint) -> Int? {
        guard let chapter, let page = textPage(nearest: point) else { return nil }
        let inPage = CGPoint(x: point.x - page.frame.minX, y: point.y - page.frame.minY)
        guard let character = BrowserTextGeometry.range(at: inPage, in: page.list, source: chapter.text, nearest: true) else { return nil }
        guard let before = BrowserTextGeometry.caret(at: character.location, isEnd: false, in: page.list),
              let after = BrowserTextGeometry.caret(at: NSMaxRange(character), isEnd: true, in: page.list) else { return character.location }
        let isAfter = isVertical(in: page.list, at: character)
            ? abs(inPage.y - after.y) < abs(inPage.y - before.y) : abs(inPage.x - after.x) < abs(inPage.x - before.x)
        return isAfter ? NSMaxRange(character) : character.location
    }

    private func isVertical(in list: DisplayList, at character: NSRange) -> Bool {
        list.items.contains { item in
            guard case .text(let text) = item, NSLocationInRange(character.location, text.sourceRange) else { return false }
            return text.writingMode.isVertical || text.isCombinedUpright
        }
    }
}
