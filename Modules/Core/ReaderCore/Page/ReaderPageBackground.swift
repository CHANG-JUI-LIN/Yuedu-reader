#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// A reader background picture on a page: aspect-filled and centred.
enum ReaderPageBackground {
    nonisolated static func draw(_ image: PlatformImage, in bounds: CGRect) {
        let drawRect = imageRect(for: image.size, in: bounds)
        image.draw(in: drawRect)
    }

    /// `image` as `draw` puts it on a page, at the page's own pixels: drawing it there again
    /// is a copy. A picture with no more pixels than the page is returned as it is.
    nonisolated static func fitted(_ image: PlatformImage, toPage pageSize: CGSize, scale: CGFloat) -> PlatformImage {
        let pagePixels = pageSize.width * pageSize.height * scale * scale
        let imagePixels = image.size.width * image.size.height * image.scale * image.scale
        guard pagePixels > 0, imagePixels > pagePixels else { return image }
        return PlatformImageRenderer.image(size: pageSize, scale: scale) { _ in
            draw(image, in: CGRect(origin: .zero, size: pageSize))
        }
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
