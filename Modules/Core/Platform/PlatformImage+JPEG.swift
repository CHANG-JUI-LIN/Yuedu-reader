//
//  PlatformImage+JPEG.swift
//  yuedu app
//
//  `jpegData(compressionQuality:)` on the Mac, the name `UIImage` gives it on iOS, so the code
//  that saves covers as JPEG is the same on both platforms.
//

#if canImport(AppKit) && !canImport(UIKit)
import AppKit

extension NSImage {
    /// The image as JPEG; `compressionQuality` runs from 0 (smallest) to 1 (best), as on iOS.
    /// Nil when the image has no bitmap to encode.
    func jpegData(compressionQuality: CGFloat) -> Data? {
        guard let cgImage = cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return NSBitmapImageRep(cgImage: cgImage)
            .representation(using: .jpeg, properties: [.compressionFactor: compressionQuality])
    }
}
#endif
