import YueduCoreText
import CoreText
import UIKit

protocol ScrollFragmentMeasuring {
    var chapterIndex: Int { get }
    var charRange: CFRange { get }
}

extension CoreTextChunk: ScrollFragmentMeasuring {}

/// A row of the scroll host: a paint tile of a laid-out chapter, or a chapter's placeholder.
enum ReaderScrollItem: ScrollFragmentMeasuring {
    case browser(BrowserScrollTile)
    /// A chapter standing on its 載入中 or 章節載入失敗 row. Takes no character: every offset
    /// query answers with the chapter's start, and no point in it is a string index.
    case placeholder(ScrollChapterPlaceholder)

    var chapterIndex: Int {
        switch self {
        case .browser(let t): t.chapter.spineIndex
        case .placeholder(let p): p.chapterIndex
        }
    }
    var charRange: CFRange {
        switch self {
        case .browser(let t): t.charRange
        case .placeholder: CFRange(location: 0, length: 0)
        }
    }
    var height: CGFloat {
        switch self {
        case .browser(let t): t.documentRect.height
        case .placeholder(let p): p.size.height
        }
    }
    var width: CGFloat {
        switch self {
        case .browser(let t): t.documentRect.width
        case .placeholder(let p): p.size.width
        }
    }
    /// The text the row draws. A placeholder's is its title and message, never the chapter's:
    /// `CoreTextScrollEngine.chapterText(forSpine:)` reads no placeholder.
    var attributedString: NSAttributedString {
        switch self {
        case .browser(let t): t.chapter.attributedString
        case .placeholder(let p): p.text
        }
    }
    var writingMode: ReaderWritingMode {
        switch self {
        case .browser(let t): t.chapter.writingMode
        case .placeholder(let p): p.writingMode
        }
    }
    func topOffset(forCharacterIndex offset: Int) -> CGFloat? {
        switch self {
        case .browser(let t):
            guard !t.chapter.writingMode.isVertical else { return nil }
            return offset <= 0 ? 0 : max(0, t.chapter.documentY(for: offset) - t.documentRect.minY)
        case .placeholder(let p): return p.writingMode.isVertical ? nil : 0
        }
    }
    /// Where the line showing `offset` starts, from this item's top: what a viewport anchor
    /// measured on screen. `topOffset` puts a chapter's offset 0 at the chapter's top edge,
    /// above its first line's margin, which is where opening a chapter belongs. An anchor is
    /// a line the reader is looking at: resolved at that edge, every layout that arrived
    /// while a chapter's first line was the topmost one on screen — below a video or a map
    /// page, or just past a chapter's start — moved the reader by the line's margin.
    func anchorTop(forCharacterIndex offset: Int) -> CGFloat? {
        switch self {
        case .browser(let t):
            guard !t.chapter.writingMode.isVertical else { return nil }
            return t.chapter.documentY(for: offset) - t.documentRect.minY
        case .placeholder(let p): return p.writingMode.isVertical ? nil : 0
        }
    }
    /// How far left of this item's right edge the column showing `offset` starts. `nil` puts it
    /// at the right edge.
    ///
    /// A browser tile is a paint window cut every screen width, not a unit of layout, so only the
    /// chapter's start belongs at its edge; any other offset's column can stand anywhere in the
    /// tile, or start in the one before it (a negative distance).
    func rightOffset(forCharacterIndex offset: Int) -> CGFloat? {
        switch self {
        case .browser(let t):
            guard t.chapter.writingMode.isVertical, offset > 0,
                  let edge = t.chapter.document.columnRightEdge(forCharOffset: offset) else { return nil }
            return t.documentRect.maxX - edge
        case .placeholder: return nil
        }
    }
    /// The first character of the vertical-writing column at item-local `x`, found by `x` alone.
    func readingOffset(atHorizontalOffset x: CGFloat) -> Int? {
        switch self {
        case .browser(let t):
            guard t.chapter.writingMode.isVertical else { return nil }
            return t.chapter.document.columnStart(atDocumentX: x + t.documentRect.minX)
        case .placeholder(let p): return p.writingMode.isVertical ? 0 : nil
        }
    }
    /// The first character of the line at item-local `y`, found by `y` alone.
    func readingOffset(atVerticalOffset y: CGFloat) -> Int? {
        switch self {
        case .browser(let t):
            guard !t.chapter.writingMode.isVertical else { return nil }
            return t.chapter.sourceOffset(at: y + t.documentRect.minY)
        case .placeholder(let p): return p.writingMode.isVertical ? nil : 0
        }
    }
    func stringIndex(atLocalPoint point: CGPoint) -> Int? {
        switch self {
        case .browser(let t):
            let documentPoint = CGPoint(x: point.x + t.documentRect.minX, y: point.y + t.documentRect.minY)
            if t.chapter.document.sourceText.isEmpty { return 0 }
            for item in t.chapter.document.displayList.items {
                if case .image(let image) = item, !image.isBackgroundPaint,
                   image.rect.rawValue.contains(documentPoint) { return image.sourceRange.location }
            }
            return BrowserTextGeometry.range(at: documentPoint,
                in: t.chapter.document.displayList, source: t.chapter.document.sourceText as NSString, nearest: true)?.location
        case .placeholder: return nil
        }
    }
}

extension BrowserScrollChapter {
    func tiles(width: CGFloat, heightCap: CGFloat = 2000) -> [ReaderScrollItem] {
        var tiles: [ReaderScrollItem] = []
        // Collection order is reading order: vertical-rl starts at the document's
        // right edge. Tiles are paint windows, never separately laid-out pages.
        let extent = writingMode.isVertical ? document.contentWidth : document.contentHeight
        let cap = max(1, heightCap)
        var advance: CGFloat = 0
        while advance < extent {
            let length = min(cap, extent - advance)
            let rect = writingMode.isVertical
                ? CGRect(x: extent - advance - length, y: 0, width: length, height: document.contentHeight)
                : CGRect(x: 0, y: advance, width: width, height: length)
            let list = document.items(in: rect)
            let ranges: [NSRange] = list.items.compactMap {
                switch $0 {
                case .text(let text): return text.sourceRange
                case .image(let image): return image.isBackgroundPaint ? nil : image.sourceRange
                case .fill: return nil
                }
            }.filter { $0.length > 0 }
            let start = ranges.map(\.location).min() ?? (writingMode.isVertical ? ((document.sourceText as NSString).length) : sourceOffset(at: advance))
            let end = ranges.map { NSMaxRange($0) }.max() ?? (snapshot?.sourceOffset(at: advance + length) ?? start)
            tiles.append(.browser(BrowserScrollTile(chapter: self, documentRect: rect,
                charRange: CFRange(location: start, length: end - start))))
            advance += length
        }
        return tiles
    }
}
