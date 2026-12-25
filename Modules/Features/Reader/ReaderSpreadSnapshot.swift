import UIKit

/// The picture of a double-page spread, made from its pages' snapshots.
@MainActor
enum ReaderSpreadSnapshot {
    /// - Returns: nil when neither side has a snapshot. A side without one is left blank.
    static func compose(left: UIImage?, right: UIImage?, gutter: CGFloat, backgroundColor: UIColor) -> UIImage? {
        guard let reference = left ?? right else { return nil }
        let pageWidth = reference.size.width
        let pageHeight = max(left?.size.height ?? 0, right?.size.height ?? 0)
        let size = CGSize(width: pageWidth * 2 + gutter, height: pageHeight)
        let format = UIGraphicsImageRendererFormat()
        // The pages' own density: the renderer's default is the main screen's, which is not
        // the one the reader is on when it is on another display.
        format.scale = reference.scale
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            backgroundColor.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            left?.draw(in: CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight))
            right?.draw(in: CGRect(x: pageWidth + gutter, y: 0, width: pageWidth, height: pageHeight))
        }
    }
}
