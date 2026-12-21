import UIKit

/// A reader background picture on a page: aspect-filled and centred.
enum ReaderPageBackground {
    nonisolated static func draw(_ image: UIImage, in bounds: CGRect) {
        let drawRect = imageRect(for: image.size, in: bounds)
        image.draw(in: drawRect)
    }

    nonisolated static func imageRect(for imageSize: CGSize, in bounds: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, bounds.width > 0, bounds.height > 0 else {
            return bounds
        }
        let ratio = max(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let size = CGSize(width: imageSize.width * ratio, height: imageSize.height * ratio)
        return CGRect(
            x: bounds.minX + (bounds.width - size.width) / 2,
            y: bounds.minY + (bounds.height - size.height) / 2,
            width: size.width,
            height: size.height
        )
    }
}
