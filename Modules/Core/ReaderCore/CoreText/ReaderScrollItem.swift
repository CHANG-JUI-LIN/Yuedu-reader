import YueduCoreText
import CoreText
import UIKit

protocol ScrollFragmentMeasuring {
    var chapterIndex: Int { get }
    var charRange: CFRange { get }
}

extension CoreTextChunk: ScrollFragmentMeasuring {}

/// A Browser paint tile and a Legacy layout chunk remain distinct owners.
/// The collection's ordering/geometry contract does not depend on either layout engine.
enum ReaderScrollItem: ScrollFragmentMeasuring {
    case legacy(CoreTextChunk)
    case browser(BrowserScrollTile)

    var legacyChunk: CoreTextChunk? { if case .legacy(let chunk) = self { return chunk }; return nil }
    var chapterIndex: Int { switch self { case .legacy(let c): c.chapterIndex; case .browser(let t): t.chapter.spineIndex } }
    var charRange: CFRange { switch self { case .legacy(let c): c.charRange; case .browser(let t): t.charRange } }
    var height: CGFloat { switch self { case .legacy(let c): c.height; case .browser(let t): t.documentRect.height } }
    var width: CGFloat { switch self { case .legacy(let c): c.width; case .browser(let t): t.documentRect.width } }
    var attributedString: NSAttributedString { switch self { case .legacy(let c): c.attributedString; case .browser(let t): t.chapter.attributedString } }
    var writingMode: ReaderWritingMode {
        switch self { case .legacy(let c): c.writingMode; case .browser(let t): t.chapter.writingMode }
    }
    var isMaterialized: Bool { legacyChunk?.isMaterialized ?? true }
    var isImageOnly: Bool { legacyChunk?.isImageOnly ?? false }
    var frame: CTFrame? { legacyChunk?.frame }
    var attachments: [CoreTextPaginator.RenderedAttachment] { legacyChunk?.attachments ?? [] }
    var blockRenderables: [CoreTextPaginator.RenderedBlockRenderable] { legacyChunk?.blockRenderables ?? [] }
    var pageBackgroundColor: UIColor? { legacyChunk?.pageBackgroundColor }
    var pageBackgroundImage: UIImage? { legacyChunk?.pageBackgroundImage }
    func materializeFrameIfNeeded() { legacyChunk?.materializeFrameIfNeeded() }
    func applyBuiltFrame(_ frame: CoreTextChunk.BuiltFrame) { legacyChunk?.applyBuiltFrame(frame) }
    func evictFrame() { legacyChunk?.evictFrame() }
    func topOffset(forCharacterIndex offset: Int) -> CGFloat? {
        switch self {
        case .legacy(let c): return c.topOffset(forCharacterIndex: offset)
        case .browser(let t):
            guard !t.chapter.writingMode.isVertical else { return nil }
            return offset <= 0 ? 0 : max(0, t.chapter.documentY(for: offset) - t.documentRect.minY)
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
        case .legacy(let c): return c.topOffset(forCharacterIndex: offset)
        case .browser(let t):
            guard !t.chapter.writingMode.isVertical else { return nil }
            return t.chapter.documentY(for: offset) - t.documentRect.minY
        }
    }
    /// `CoreTextChunk.rightOffset(forCharacterIndex:)` for either engine: how far left of this
    /// item's right edge the column showing `offset` starts. `nil` puts it at the right edge.
    ///
    /// A browser tile is a paint window cut every screen width, not a unit of layout, so only the
    /// chapter's start belongs at its edge; any other offset's column can stand anywhere in the
    /// tile, or start in the one before it (a negative distance).
    func rightOffset(forCharacterIndex offset: Int) -> CGFloat? {
        switch self {
        case .legacy(let c): return c.rightOffset(forCharacterIndex: offset)
        case .browser(let t):
            guard t.chapter.writingMode.isVertical, offset > 0,
                  let edge = t.chapter.document.columnRightEdge(forCharOffset: offset) else { return nil }
            return t.documentRect.maxX - edge
        }
    }
    /// `CoreTextChunk.readingOffset(atHorizontalOffset:)` for either engine: the first character
    /// of the vertical-writing column at item-local `x`, found by `x` alone.
    func readingOffset(atHorizontalOffset x: CGFloat) -> Int? {
        switch self {
        case .legacy(let c): return c.readingOffset(atHorizontalOffset: x)
        case .browser(let t):
            guard t.chapter.writingMode.isVertical else { return nil }
            return t.chapter.document.columnStart(atDocumentX: x + t.documentRect.minX)
        }
    }
    /// `CoreTextChunk.readingOffset(atVerticalOffset:)` for either engine: the first character
    /// of the line at item-local `y`, found by `y` alone.
    func readingOffset(atVerticalOffset y: CGFloat) -> Int? {
        switch self {
        case .legacy(let c): return c.readingOffset(atVerticalOffset: y)
        case .browser(let t):
            guard !t.chapter.writingMode.isVertical else { return nil }
            return t.chapter.sourceOffset(at: y + t.documentRect.minY)
        }
    }
    func stringIndex(atLocalPoint point: CGPoint) -> Int? {
        switch self {
        case .legacy(let c): return c.stringIndex(atLocalPoint: point)
        case .browser(let t):
            let documentPoint = CGPoint(x: point.x + t.documentRect.minX, y: point.y + t.documentRect.minY)
            if t.chapter.document.sourceText.isEmpty { return 0 }
            for item in t.chapter.document.displayList.items {
                if case .image(let image) = item, !image.isBackgroundPaint,
                   image.rect.rawValue.contains(documentPoint) { return image.sourceRange.location }
            }
            return BrowserTextGeometry.range(at: documentPoint,
                in: t.chapter.document.displayList, source: t.chapter.document.sourceText as NSString, nearest: true)?.location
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
