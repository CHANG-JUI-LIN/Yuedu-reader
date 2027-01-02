import CoreText
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreText

/// A scroll-mode chapter with no content to show: its title over 載入中…, or over 章節載入失敗.
/// Laid out once, by Core Text, in the segment's writing mode: a block as wide as the column,
/// or columns down the screen from the right. Its text is not the chapter's, so it takes no
/// character: no position, progress, selection or narration reads it (`ReaderScrollItem`).
/// Immutable once made.
final class ScrollChapterPlaceholder {
    let chapterIndex: Int
    let kind: ReaderScrollEngine.ChapterPlaceholder
    let writingMode: ReaderWritingMode
    /// The row's text, as drawn.
    let text: NSAttributedString
    /// Across the scroll axis the column's `contentWidth`; along it, `minimumExtent`, or longer
    /// where the text needs it. The text stands at the row's start.
    let size: CGSize
    /// What VoiceOver reads for the row: the title, then the message.
    let accessibilityLabel: String
    private let frame: CTFrame

    /// - Parameter minimumExtent: along the scroll axis: one screen, as paged mode gives the chapter
    ///   a page. As short as its text, a chapter asked for in 目錄 between two others not downloaded
    ///   could not scroll to the top: the three together were shorter than the screen, and the one
    ///   before it stood there instead (FB-399, FB-236).
    init(chapterIndex: Int, kind: ReaderScrollEngine.ChapterPlaceholder, title: String,
         settings: ReaderRenderSettings, contentWidth: CGFloat, minimumExtent: CGFloat = 0) {
        self.chapterIndex = chapterIndex
        self.kind = kind
        writingMode = settings.writingMode
        let message = localized(kind == .loading ? "載入中…" : "章節載入失敗")
        let titleStyle = settings.chapterTitleStyle
        let shownTitle = titleStyle.visible ? title : ""
        accessibilityLabel = [shownTitle, message].filter { !$0.isEmpty }.joined(separator: "\n")

        let text = NSMutableAttributedString()
        if !shownTitle.isEmpty {
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = titleStyle.alignment.nsTextAlignment
            paragraph.paragraphSpacing = max(titleStyle.bottomSpacing, settings.fontSize)
            text.append(NSAttributedString(string: shownTitle + "\n", attributes: [
                .font: UserReaderFontResolver.titleFont(size: titleStyle.size, weight: titleStyle.weight,
                                                        postScriptName: titleStyle.nameFontName()),
                .foregroundColor: settings.textColor,
                .paragraphStyle: paragraph,
            ]))
        }
        let body = NSMutableParagraphStyle()
        body.alignment = .center
        text.append(NSAttributedString(string: message, attributes: [
            .font: UserReaderFontResolver.bodyFont(size: settings.fontSize, isBold: false),
            .foregroundColor: settings.textColor.withAlphaComponent(0.5),
            .paragraphStyle: body,
        ]))
        self.text = text

        let framesetter = CTFramesetterCreateWithAttributedString(text)
        let all = CFRange(location: 0, length: 0)
        let across = max(1, contentWidth)
        guard settings.writingMode.isVertical else {
            let fit = CTFramesetterSuggestFrameSizeWithConstraints(
                framesetter, all, nil, CGSize(width: across, height: .greatestFiniteMagnitude), nil)
            size = CGSize(width: across, height: ceil(max(fit.height, minimumExtent, 1)))
            frame = CTFramesetterCreateFrame(framesetter, all, CGPath(rect: CGRect(origin: .zero, size: size),
                                                                      transform: nil), nil)
            return
        }
        // Columns run down `contentWidth` and stack leftwards from the path's right edge, so the
        // frame laid out in a wide path is cut to the row's width without moving them.
        let attributes = [kCTFrameProgressionAttributeName: CTFrameProgression.rightToLeft.rawValue] as CFDictionary
        let wide = CTFramesetterCreateFrame(framesetter, all, CGPath(
            rect: CGRect(x: 0, y: 0, width: Self.verticalProbeWidth, height: across), transform: nil), attributes)
        size = CGSize(width: max(min(Self.verticalProbeWidth, Self.usedWidth(of: wide) + 2), ceil(minimumExtent)),
                      height: across)
        frame = CTFramesetterCreateFrame(framesetter, all, CGPath(rect: CGRect(origin: .zero, size: size),
                                                                  transform: nil), attributes)
    }

    /// Wider than a title and a message ever stand in columns.
    private static let verticalProbeWidth: CGFloat = 2000

    /// From the left edge of the leftmost column to the right edge of the rightmost.
    private static func usedWidth(of frame: CTFrame) -> CGFloat {
        let lines = CTFrameGetLines(frame) as! [CTLine]
        guard !lines.isEmpty else { return 1 }
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: lines.count), &origins)
        var minX = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude
        for (line, origin) in zip(lines, origins) {
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            _ = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
            minX = min(minX, origin.x - descent)
            maxX = max(maxX, origin.x + ascent)
        }
        guard minX.isFinite, maxX.isFinite, maxX > minX else { return 1 }
        return ceil(maxX - minX)
    }

    /// Draws the text into `context`, its origin the row's top left in UIKit coordinates.
    func draw(in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.textMatrix = .identity
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        guard writingMode.isVertical else {
            CTFrameDraw(frame, context)
            return
        }
        // A vertical line's own x axis runs down its column: each line is drawn turned onto it.
        let lines = CTFrameGetLines(frame) as! [CTLine]
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: lines.count), &origins)
        for (line, origin) in zip(lines, origins) {
            context.saveGState()
            context.translateBy(x: origin.x, y: origin.y)
            context.rotate(by: -.pi / 2)
            context.textPosition = .zero
            CTLineDraw(line, context)
            context.restoreGState()
        }
    }
}
