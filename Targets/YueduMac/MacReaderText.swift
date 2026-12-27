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

// MARK: - Text on screen

/// A part of a chapter on screen: a page, or as much of the chapter as a scrolling window shows.
struct MacReaderTextArea {
    let list: DisplayList
    /// Where `list` sits in the window's pages.
    let frame: CGRect
    let chapter: MacReaderChapterText
    let links: LinkInteractionRegionSet
    /// The videos, sounds and web pages in it, by the picture each is drawn as.
    let media: [Int: EPUBMediaAttachment]

    fileprivate func local(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x - frame.minX, y: point.y - frame.minY) }

    fileprivate func distance(to point: CGPoint) -> CGFloat {
        max(frame.minX - point.x, 0, point.x - frame.maxX) + max(frame.minY - point.y, 0, point.y - frame.maxY)
    }

    fileprivate func isVertical(at character: NSRange) -> Bool {
        list.items.contains { item in
            guard case .text(let text) = item, NSLocationInRange(character.location, text.sourceRange) else { return false }
            return text.writingMode.isVertical || text.isCombinedUpright
        }
    }
}

/// Points and rects are in the space of the areas' frames.
extension [MacReaderTextArea] {
    /// The area nearest to `point`: a drag past a page's edge goes on along that edge.
    private func nearest(to point: CGPoint, spine: Int? = nil) -> MacReaderTextArea? {
        filter { spine == nil || $0.chapter.spineIndex == spine }.min { $0.distance(to: point) < $1.distance(to: point) }
    }

    func chapter(_ spine: Int) -> MacReaderChapterText? { first { $0.chapter.spineIndex == spine }?.chapter }

    /// Where `text` is drawn, line by line; empty with none of it on screen.
    func rects(of text: MacReaderTextRange) -> [CGRect] {
        filter { $0.chapter.spineIndex == text.spineIndex }.flatMap { area in
            BrowserTextGeometry.rects(in: area.list, range: text.range)
                .map { $0.offsetBy(dx: area.frame.minX, dy: area.frame.minY) }
        }
    }

    /// The character drawn at `point`; nil off the text.
    func character(at point: CGPoint) -> MacReaderTextRange? {
        guard let area = nearest(to: point) else { return nil }
        let point = area.local(point)
        guard let range = BrowserTextGeometry.range(at: point, in: area.list, source: area.chapter.text),
              BrowserTextGeometry.rects(in: area.list, range: range).contains(where: { $0.contains(point) }) else { return nil }
        return MacReaderTextRange(spineIndex: area.chapter.spineIndex, range: range)
    }

    /// The word at `point`, or nil off the text.
    func word(at point: CGPoint) -> MacReaderTextRange? {
        guard let character = character(at: point), let chapter = chapter(character.spineIndex) else { return nil }
        return MacReaderTextRange(spineIndex: character.spineIndex, range: chapter.word(at: character.range.location))
    }

    /// The place between two characters nearest to `point`, where a selection starts or ends: in
    /// chapter `spine` once it has started there.
    func caret(nearest point: CGPoint, in spine: Int? = nil) -> CoreTextReadingPosition? {
        guard let area = nearest(to: point, spine: spine) else { return nil }
        let point = area.local(point)
        guard let character = BrowserTextGeometry.range(at: point, in: area.list, source: area.chapter.text, nearest: true) else { return nil }
        func place(_ offset: Int) -> CoreTextReadingPosition { .init(spineIndex: area.chapter.spineIndex, charOffset: offset) }
        guard let before = BrowserTextGeometry.caret(at: character.location, isEnd: false, in: area.list),
              let after = BrowserTextGeometry.caret(at: NSMaxRange(character), isEnd: true, in: area.list) else { return place(character.location) }
        let isAfter = area.isVertical(at: character)
            ? abs(point.y - after.y) < abs(point.y - before.y) : abs(point.x - after.x) < abs(point.x - before.x)
        return place(isAfter ? NSMaxRange(character) : character.location)
    }

    /// The link at `point`.
    func link(at point: CGPoint) -> LinkInteractionRegion? {
        first { $0.frame.contains(point) }.flatMap { $0.links.hitTest($0.local(point)) }
    }

    /// The videos, sounds and web pages on screen, and where each is drawn.
    var media: [(media: EPUBMediaAttachment, frame: CGRect)] {
        flatMap { area in
            area.list.items.compactMap { item in
                guard case .image(let image) = item, !image.isBackgroundPaint, let media = area.media[image.nodeID] else { return nil }
                return (media, image.rect.rawValue.offsetBy(dx: area.frame.minX, dy: area.frame.minY))
            }
        }
    }

    /// The picture at `point`.
    func picture(at point: CGPoint) -> DisplayImageItem? {
        guard let area = first(where: { $0.frame.contains(point) }) else { return nil }
        for case .image(let image) in area.list.items where !image.isBackgroundPaint && image.rect.rawValue.contains(area.local(point)) {
            return image
        }
        return nil
    }
}

extension MacReaderSpread {
    /// The pages that hold text.
    var textAreas: [MacReaderTextArea] {
        guard let chapter else { return [] }
        return pages.indices.compactMap { index in
            guard case .page(let list, _) = pages[index].content else { return nil }
            return MacReaderTextArea(list: list, frame: arrangement.frame(ofPage: index, readsRightToLeft: readsRightToLeft),
                                     chapter: chapter, links: pages[index].links, media: pages[index].media)
        }
    }
}
