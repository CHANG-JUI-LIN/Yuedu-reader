#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import CoreText
import YueduCoreText

/// 閱讀設定 › 文字底線 as it is drawn: a line under every line of text.
struct ReaderTextUnderline: Equatable, Sendable {
    var colorHex: UInt32
    var thickness: CGFloat
    /// How far below the baseline the line runs.
    var offset: CGFloat
    var style: ReaderTextUnderlineStyle

    /// The setting as last published, for drawing on any thread; nil while it is off.
    static var current: ReaderTextUnderline? {
        #if os(iOS)
        return ReaderTextUnderline(GlobalSettingsSnapshot.current)
        #else
        // The Mac app has no 文字底線 setting and publishes no snapshot.
        return nil
        #endif
    }

    init(colorHex: UInt32, thickness: CGFloat, offset: CGFloat, style: ReaderTextUnderlineStyle) {
        self.colorHex = colorHex
        self.thickness = thickness
        self.offset = max(1, offset)
        self.style = style
    }

    init?(_ settings: GlobalSettingsSnapshot) {
        guard settings.readerTextUnderlineDecorationEnabled else { return nil }
        self.init(colorHex: settings.readerTextUnderlineDecorationColorHex,
                  thickness: CGFloat(settings.readerTextUnderlineThickness),
                  offset: CGFloat(settings.readerTextUnderlineOffset),
                  style: settings.readerTextUnderlineStyle)
    }

    /// Strokes the line from `start` to `end`.
    func stroke(from start: CGPoint, to end: CGPoint, in context: CGContext) {
        context.setStrokeColor(PlatformColor(rgbHex: colorHex).withAlphaComponent(0.45).cgColor)
        context.setLineWidth(thickness)
        switch style {
        case .solid:
            context.setLineCap(.round)
            context.setLineDash(phase: 0, lengths: [])
        case .dashed:
            context.setLineCap(.butt)
            context.setLineDash(phase: 0, lengths: [max(thickness * 3, 2), max(thickness * 2, 1.5)])
        case .dotted:
            // Zero-length dashes with round caps are dots.
            context.setLineCap(.round)
            context.setLineDash(phase: 0, lengths: [0, max(thickness * 2.5, 2)])
        }
        context.move(to: start)
        context.addLine(to: end)
        context.strokePath()
    }
}

/// Where 文字底線 runs in a display list: one line per line of text, from its first box to its
/// last, the pictures on it (a gaiji, a 段評 bubble) included and the space it ends with left out.
/// Blank lines and vertical writing have none.
///
/// The package calls the decoration hook once per text item, and a line holds one item per inline
/// box; scroll mode also rasterises a line in several bitmaps, none of which sees the others'
/// items (`HighlightLineSpans`). So each item strokes the whole line, clipped to the stretch it
/// owns: from its own start to the next item's. The stretches meet without overlapping, and the
/// dashes are those of one line.
struct ReaderTextUnderlineLines: Sendable {
    private struct Line: Sendable {
        let baseline: CGFloat
        var minX: CGFloat
        var maxX: CGFloat
        /// Where each text item starts, ascending.
        var starts: [CGFloat]
    }

    /// How far one item's stretch goes past the item on either side.
    private struct Reach: Sendable {
        var leading: CGFloat = 0
        var trailing: CGFloat = 0
    }

    let style: ReaderTextUnderline?
    private let lines: [Line]
    /// By the item's drawn text, which is all the package gives when it asks for paint bounds.
    /// Items that read the same share the longest reach.
    private let reaches: [String: Reach]
    /// Items of one line share one baseline value; the hook recovers it through the CTM, which
    /// can be off by rounding.
    private static let tolerance: CGFloat = 0.5
    private static let noWidth = 0.01
    /// Clip extent across the line, and past its two ends: unbounded in effect.
    private static let far: CGFloat = 1_000_000

    /// - Parameter items: Whole lines, in the space the lines are drawn in.
    init(_ items: some Sequence<DisplayItem>, style: ReaderTextUnderline?) {
        self.style = style
        guard style != nil else {
            lines = []
            reaches = [:]
            return
        }
        var lines: [Line] = []
        var reaches: [String: Reach] = [:]
        for row in Self.rows(items) {
            guard let line = row.line else { continue }
            lines.append(line)
            for (index, piece) in row.pieces.enumerated() {
                let end = index + 1 < row.pieces.count ? row.pieces[index + 1].rect.minX : line.maxX
                let reach = Reach(leading: index == 0 ? max(0, piece.rect.minX - line.minX) : 0,
                                  trailing: max(0, end - piece.rect.maxX))
                let key = piece.attributedText.string
                let known = reaches[key] ?? Reach()
                reaches[key] = Reach(leading: max(known.leading, reach.leading),
                                     trailing: max(known.trailing, reach.trailing))
            }
        }
        self.lines = lines
        self.reaches = reaches
    }

    /// What an item's stretch may paint, in the line's own space (origin on the baseline, y up);
    /// null for an item with none.
    func paintBounds(line: CTLine, text: NSAttributedString) -> CGRect {
        guard let style, let reach = reaches[text.string] else { return .null }
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        // A round cap goes half a thickness past the line's ends; a whole one covers rounding too.
        return CGRect(x: -reach.leading - style.thickness, y: -style.offset - style.thickness,
                      width: reach.leading + width + reach.trailing + style.thickness * 2,
                      height: style.thickness * 2)
    }

    /// Paints the stretch of the item the decoration hook is called for.
    /// - Parameters:
    ///   - text: The item's drawn line.
    ///   - base: The context's CTM in the display list's space.
    ///   - origin: Where that space's origin sits among the lines.
    func paint(_ text: CTLine, base: CGAffineTransform, origin: CGPoint, context: CGContext) {
        // An item of no width (a character the reader hides) starts where the next one does.
        guard let style, !lines.isEmpty, CTLineGetTypographicBounds(text, nil, nil, nil) > Self.noWidth else { return }
        let toList = context.ctm.concatenating(base.inverted())
        // A turned item is in no horizontal line.
        guard abs(toList.b) <= abs(toList.a) else { return }
        let item = CGPoint(x: toList.tx + origin.x, y: toList.ty + origin.y)
        for line in lines where abs(line.baseline - item.y) <= Self.tolerance {
            guard let index = line.starts.firstIndex(where: { abs($0 - item.x) <= Self.tolerance }) else { continue }
            let scale = max(1, hypot(base.a, base.b))
            // Snapped in device pixels, so neighbouring stretches meet without a seam or a
            // second coat of a translucent colour.
            func snapped(_ x: CGFloat) -> CGFloat { ((x - origin.x) * scale).rounded() / scale }
            let lower = index == 0 ? -Self.far : snapped(line.starts[index])
            let upper = index + 1 < line.starts.count ? snapped(line.starts[index + 1]) : Self.far
            context.saveGState()
            context.concatenate(toList.inverted())
            context.clip(to: CGRect(x: lower, y: -Self.far, width: upper - lower, height: Self.far * 2))
            let y = line.baseline - origin.y + style.offset
            style.stroke(from: CGPoint(x: line.minX - origin.x, y: y),
                         to: CGPoint(x: line.maxX - origin.x, y: y), in: context)
            context.restoreGState()
            return
        }
    }

    // MARK: - Finding the lines

    /// One line of text being put together.
    private struct Row {
        var pieces: [DisplayTextItem]
        var pictures: [CGRect] = []

        var baseline: CGFloat { pieces[0].baselineY }
        /// The line box: pictures on the line stand in it, blocks under it do not.
        var box: CGRect { pieces.dropFirst().reduce(pieces[0].rect.rawValue) { $0.union($1.rect.rawValue) } }
        var minX: CGFloat { min(box.minX, pictures.map(\.minX).min() ?? .infinity) }
        var maxX: CGFloat { max(box.maxX, pictures.map(\.maxX).max() ?? -.infinity) }

        func holds(_ item: DisplayTextItem) -> Bool {
            guard abs(item.baselineY - baseline) <= tolerance else { return false }
            // Every piece of a line but a ruby's shares its shaped line. A ruby's base has its
            // own, set in by half of what its reading is wider: it is on the line when it is
            // beside it, as two table cells on one baseline are not.
            if let line = item.ctLine, pieces.contains(where: { $0.ctLine === line }) { return true }
            return isBeside(item.rect.rawValue, within: item.font.pointSize * 1.5)
        }

        func holds(picture: CGRect) -> Bool {
            let box = box
            return min(picture.maxY, box.maxY) - max(picture.minY, box.minY) > 1
                && isBeside(picture, within: pieces[0].font.pointSize)
        }

        private func isBeside(_ rect: CGRect, within gap: CGFloat) -> Bool {
            rect.minX - maxX <= gap && minX - rect.maxX <= gap
        }

        /// Nil for a blank line.
        var line: Line? {
            guard let last = pieces.last(where: { !Self.isBlank($0) }) else { return nil }
            var end = last.rect.maxX
            if last.text.last?.isWhitespace == true {
                end -= CGFloat(CTLineGetTrailingWhitespaceWidth(CTLineCreateWithAttributedString(last.attributedText)))
            }
            end = max(end, pictures.map(\.maxX).max() ?? end)
            guard end - minX > 2 else { return nil }
            return Line(baseline: baseline, minX: minX, maxX: end, starts: pieces.map(\.rect.minX))
        }

        private static func isBlank(_ item: DisplayTextItem) -> Bool {
            item.text.allSatisfy(\.isWhitespace)
        }
    }

    private static func rows(_ items: some Sequence<DisplayItem>) -> [Row] {
        var rows: [Row] = []
        // Pictures no line has taken: one that starts a line comes before its text.
        var leading: [CGRect] = []
        for item in items {
            switch item {
            case .text(let text) where isLineText(text):
                // A ruby's reading is not line text, so the open line is always the last one.
                if let last = rows.last, last.holds(text) {
                    rows[rows.count - 1].pieces.append(text)
                } else {
                    rows.append(Row(pieces: [text]))
                }
                for picture in leading.reversed() where rows[rows.count - 1].holds(picture: picture) {
                    rows[rows.count - 1].pictures.append(picture)
                }
                leading = []
            case .image(let image) where !image.isBackgroundPaint && image.writingMode == .horizontal
                && image.paintTransform == nil:
                let rect = image.rect.rawValue
                if let last = rows.last, last.holds(picture: rect) {
                    rows[rows.count - 1].pictures.append(rect)
                } else {
                    leading.append(rect)
                }
            default:
                break
            }
        }
        for index in rows.indices { rows[index].pieces.sort { $0.rect.minX < $1.rect.minX } }
        return rows
    }

    /// The text of a horizontal line: not a ruby's reading, a list's number or a style sheet's
    /// words, which have no characters of their own in the source, but the text the reader adds
    /// to a chapter (整章翻譯) is.
    private static func isLineText(_ item: DisplayTextItem) -> Bool {
        guard item.writingMode == .horizontal, !item.isCombinedUpright, item.paintTransform == nil,
              !item.text.isEmpty, item.rect.width > noWidth else { return false }
        if case .linear = item.sourceMapping { return true }
        return item.isAddedContent
    }
}
