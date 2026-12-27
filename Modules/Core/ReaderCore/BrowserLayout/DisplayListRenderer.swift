import YueduCoreText
import CoreGraphics
import CoreText
import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Renders a single-page DisplayList into a UIImage. Coordinates are page
/// canvas-local; the renderer owns no layout state. Glyph drawing goes through
/// UIKit text drawing (shaped by the item's font) — CoreText shaping happened
/// earlier.
///
/// `ReaderDisplayListDrawer.draw(_:in:)` is the CGContext core shared with
/// `BrowserLayoutPageView` (direct page drawing — no intermediate UIImage).
/// Phase 2C: a border box paints its FULL representation — background fill
/// (with radius), then each of the four border edges with its own style
/// (solid / dotted / dashed), clipped to the box.
enum DisplayListRenderer {

    /// `scale` is pixels per point. A picture shown in a page's place passes its display's,
    /// or its text is soft and grey beside the page drawn live (回饋中心 #368).
    static func render(
        _ list: DisplayList,
        size: CGSize,
        scale: CGFloat = 1,
        backgroundColor: PlatformColor = .white,
        readerBackgroundImage: PlatformImage? = nil,
        bars: ReaderPageBars? = nil
    ) -> PlatformImage {
        let bounds = CGRect(origin: .zero, size: size)
        return PlatformImageRenderer.image(size: size, scale: scale, opaque: true) { context in
            context.setFillColor(backgroundColor.cgColor)
            context.fill(bounds)
            // The snapshot stands in for a real page during the curl and cover
            // transitions, so it has to carry the same surface that page draws
            // — otherwise the flipping half is a flat colour and the resting
            // half is the artwork.
            if let readerBackgroundImage {
                ReaderPageBackground.draw(readerBackgroundImage, in: bounds)
            }
            ReaderDisplayListDrawer.draw(
                list,
                in: context,
                skipAuthoredBackgroundPaint: readerBackgroundImage != nil
            )
            bars?.draw(in: bounds, context: context)
        }
    }
}
