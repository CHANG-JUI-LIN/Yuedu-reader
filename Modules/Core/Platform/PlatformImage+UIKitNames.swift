//
//  PlatformImage+UIKitNames.swift
//  yuedu app
//
//  The `UIImage` names shared code uses, given to `NSImage` on the Mac, so the code that saves,
//  measures and draws images is the same on both platforms. `platformCGImage` is the one name
//  both platforms take, because `NSImage` already has a method called `cgImage`.
//

#if canImport(UIKit)
import UIKit

extension UIImage {
    /// The image's bitmap: `cgImage`.
    var platformCGImage: CGImage? { cgImage }
}
#elseif canImport(AppKit)
import AppKit

extension NSImage {
    /// An image of `cgImage` at one point per pixel, as `UIImage(cgImage:)` makes it.
    convenience init(cgImage: CGImage) {
        self.init(cgImage: cgImage, size: CGSize(width: cgImage.width, height: cgImage.height))
    }

    /// The image's bitmap, from its best representation.
    var platformCGImage: CGImage? { cgImage(forProposedRect: nil, context: nil, hints: nil) }

    /// Pixels per point, as `UIImage.scale` has it: 1 for an image without a bitmap.
    var scale: CGFloat {
        guard size.width > 0, let pixels = platformCGImage?.width else { return 1 }
        return CGFloat(pixels) / size.width
    }

    /// The image as JPEG; `compressionQuality` runs from 0 (smallest) to 1 (best), as on iOS.
    /// Nil when the image has no bitmap to encode.
    func jpegData(compressionQuality: CGFloat) -> Data? {
        guard let cgImage = platformCGImage else { return nil }
        return NSBitmapImageRep(cgImage: cgImage)
            .representation(using: .jpeg, properties: [.compressionFactor: compressionQuality])
    }

    /// The image as PNG. Nil when the image has no bitmap to encode.
    func pngData() -> Data? {
        guard let cgImage = platformCGImage else { return nil }
        return NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:])
    }
}
#endif
