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
    /// The image the bytes hold, one point per pixel: `UIImage(data:)`, under the name the Mac
    /// needs (see the AppKit side).
    convenience init?(pixelSizedData data: Data) {
        self.init(data: data)
    }

    /// The image's bitmap: `cgImage`.
    var platformCGImage: CGImage? { cgImage }

    /// The SF Symbol `name`; nil without one of that name.
    static func symbol(_ name: String, configuration: SymbolConfiguration) -> UIImage? {
        UIImage(systemName: name, withConfiguration: configuration)
    }
}
#elseif canImport(AppKit)
import AppKit

extension NSImage {
    /// An image of `cgImage` at one point per pixel, as `UIImage(cgImage:)` makes it.
    convenience init(cgImage: CGImage) {
        self.init(cgImage: cgImage, size: CGSize(width: cgImage.width, height: cgImage.height))
    }

    /// The image the bytes hold at one point per pixel, as `UIImage(data:)` reads them.
    /// `NSImage(data:)` sizes a bitmap by the DPI saved in its file: a 300 × 150-pixel PNG
    /// saved at 300 DPI comes out 72 × 36 points, and the page engine, which lays an image
    /// out at its `size`, would draw it that small and paginate around it. An image without
    /// pixels (a PDF) keeps the size it has.
    convenience init?(pixelSizedData data: Data) {
        self.init(data: data)
        guard let rep = representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 else { return }
        size = CGSize(width: rep.pixelsWide, height: rep.pixelsHigh)
    }

    /// The image's bitmap, from its best representation.
    var platformCGImage: CGImage? { cgImage(forProposedRect: nil, context: nil, hints: nil) }

    /// The SF Symbol `name`; nil without one of that name.
    static func symbol(_ name: String, configuration: SymbolConfiguration) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
    }

    /// An `NSImage` is always upright: the turn a photo's file asks for is made as it is read.
    enum Orientation { case up }
    var imageOrientation: Orientation { .up }

    /// An image of `cgImage` at `scale` pixels per point, as `UIImage(cgImage:scale:orientation:)` makes it.
    convenience init(cgImage: CGImage, scale: CGFloat, orientation: Orientation) {
        let scale = scale > 0 ? scale : 1
        self.init(cgImage: cgImage, size: CGSize(width: CGFloat(cgImage.width) / scale,
                                                 height: CGFloat(cgImage.height) / scale))
    }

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

    /// The image shrunk to fill `size` pixels at most, as UIKit's makes it; nil without a bitmap.
    func preparingThumbnail(of size: CGSize) -> NSImage? {
        guard let source = platformCGImage, size.width > 0, size.height > 0 else { return nil }
        return PlatformImageRenderer.image(size: size, scale: 1) { context in
            context.interpolationQuality = .high
            context.translateBy(x: 0, y: size.height)
            context.scaleBy(x: 1, y: -1)
            context.draw(source, in: CGRect(origin: .zero, size: size))
        }
    }

    /// What VoiceOver reads for the image.
    var accessibilityLabel: String? {
        get { accessibilityDescription }
        set { accessibilityDescription = newValue }
    }

    /// The image unchanged: `NSImage` cannot say how much of it is below the text's baseline, and
    /// YueduCoreText sets a Mac's inline pictures on it whole.
    func withBaselineOffset(fromBottom offset: CGFloat) -> NSImage { self }

    /// Whether the image draws in the colours it has or as a mask in the tint: a template image.
    enum RenderingMode { case automatic, alwaysOriginal, alwaysTemplate }

    func withRenderingMode(_ mode: RenderingMode) -> NSImage {
        guard let copy = copy() as? NSImage else { return self }
        copy.isTemplate = mode == .alwaysTemplate
        return copy
    }

    /// The image as PNG. Nil when the image has no bitmap to encode.
    func pngData() -> Data? {
        guard let cgImage = platformCGImage else { return nil }
        return NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:])
    }
}
#endif
