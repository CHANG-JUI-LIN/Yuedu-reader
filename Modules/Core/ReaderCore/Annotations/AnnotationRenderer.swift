#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreText

// MARK: - Annotation Renderer

/// What a page draws of the book's annotations, and how: highlights and underlines grouped by
/// style and color, and the badge of an annotation that has a note. The iOS page draws them in
/// overlay views (`InteractionOverlayView`, `NoteMarkerOverlayView`), the Mac's in one.
struct AnnotationRenderer {

    struct Layer {
        let rects: [CGRect]
        let style: AnnotationStyle
        let color: AnnotationColor
    }

    // MARK: - Note markers

    /// 一個「有筆記」標註在本頁上的圓圈標記。
    struct NoteMarker: Equatable {
        let annotationID: UUID
        /// 圓圈本體的 rect（已在 CoreText → UIKit 翻轉後的版面座標，未套用縮放）。
        let badgeRect: CGRect
    }

    // MARK: - One page's marks

    struct PageMarks {
        var layers: [LayerKey: [CGRect]] = [:]
        var noteMarkers: [NoteMarker] = []
        /// A vertical page's underline runs down the right of its column and a note's badge sits
        /// beside the column, as on the CoreText page.
        var isVertical = false
    }

    /// The marks of `annotations` on the page `list` draws. A note's badge goes on the page its
    /// passage starts on, which `startsHere` tells by offset.
    static func marks(
        for annotations: [CoreTextTextAnnotation], spineIndex: Int, in list: DisplayList,
        startsHere: (Int) -> Bool
    ) -> PageMarks {
        var marks = PageMarks(isVertical: isVertical(list))
        for annotation in annotations where annotation.spineIndex == spineIndex {
            let rects = BrowserTextGeometry.rects(in: list, range: annotation.range)
            guard !rects.isEmpty else { continue }
            marks.layers[LayerKey(style: annotation.style, color: annotation.color), default: []].append(contentsOf: rects)
            if let note = annotation.note, !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               startsHere(annotation.startOffset), let anchor = rects.first {
                marks.noteMarkers.append(.init(
                    annotationID: annotation.id,
                    badgeRect: NoteMarkerGeometry.badgeRect(anchoredTo: anchor, isVertical: marks.isVertical)))
            }
        }
        return marks
    }

    /// A page of a vertical chapter is one with any vertical text on it, a 縦中横 cell included: a
    /// horizontal item standing in its column, which a page can begin with or hold alone.
    private static func isVertical(_ list: DisplayList) -> Bool {
        list.items.contains { item in
            if case .text(let text) = item { return text.writingMode.isVertical || text.isCombinedUpright }
            return false
        }
    }

    /// The annotation drawn at `point` of the page.
    static func annotation(
        at point: CGPoint, among annotations: [CoreTextTextAnnotation], spineIndex: Int, in list: DisplayList
    ) -> CoreTextTextAnnotation? {
        annotations.first { annotation in
            annotation.spineIndex == spineIndex
                && BrowserTextGeometry.rects(in: list, range: annotation.range).contains { $0.contains(point) }
        }
    }

    // MARK: - Drawing

    static var underlineColor: PlatformColor { .systemRed }

    static func highlightFill(_ color: AnnotationColor) -> PlatformColor {
        color.uiColor.withAlphaComponent(0.25)
    }

    static func fill(_ rects: [CGRect], color: PlatformColor, context: CGContext) {
        context.setFillColor(color.cgColor)
        for rect in rects {
            context.fill(rect)
        }
    }

    static func underline(_ rects: [CGRect], color: PlatformColor, isVertical: Bool, context: CGContext) {
        guard !rects.isEmpty else { return }
        context.setStrokeColor(color.cgColor)
        context.setLineCap(.round)
        for rect in rects {
            if isVertical {
                let x = max(rect.minX, rect.maxX - 2)
                context.setLineWidth(max(1, min(2, rect.width * 0.08)))
                context.move(to: CGPoint(x: x, y: rect.minY))
                context.addLine(to: CGPoint(x: x, y: rect.maxY))
            } else {
                let y = max(rect.minY, rect.maxY - 2)
                context.setLineWidth(max(1, min(2, rect.height * 0.05)))
                context.move(to: CGPoint(x: rect.minX, y: y))
                context.addLine(to: CGPoint(x: rect.maxX, y: y))
            }
            context.strokePath()
        }
    }

    /// 圓底 ＋ 內縮圓角方塊，都用 `ink`（頁面上看得見的文字色）的透明度取色。
    static func drawNoteBadge(in badgeRect: CGRect, ink: PlatformColor, context: CGContext) {
        context.setFillColor(ink.withAlphaComponent(0.10).cgColor)
        context.fillEllipse(in: badgeRect)
        context.setStrokeColor(ink.withAlphaComponent(0.18).cgColor)
        context.setLineWidth(1)
        context.strokeEllipse(in: badgeRect)

        let glyphSide = badgeRect.width * 0.34
        let glyphRect = CGRect(
            x: badgeRect.midX - glyphSide / 2,
            y: badgeRect.midY - glyphSide / 2,
            width: glyphSide,
            height: glyphSide
        )
        let radius = glyphSide * 0.28
        context.setFillColor(ink.withAlphaComponent(0.45).cgColor)
        context.addPath(CGPath(roundedRect: glyphRect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.fillPath()
    }
}
