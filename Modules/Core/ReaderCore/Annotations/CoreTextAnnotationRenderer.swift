import YueduCoreText
import CoreText
import Foundation
import YueduCoreTextTypography

// MARK: - Annotation Renderer

/// The shapes the annotation overlays draw: highlight rects grouped by style and color, and
/// the badge of an annotation that has a note.
struct CoreTextAnnotationRenderer {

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
}
