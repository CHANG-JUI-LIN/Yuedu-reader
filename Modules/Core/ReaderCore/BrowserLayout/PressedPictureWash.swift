import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// The wash over a pressed link that is a picture — a comment card, above all — in the
/// picture's own shape. A box around it, as a text link gets, stood out past a card on every
/// side with corners of its own, and flashed as a frame around it at each tap (FB-371).
enum PressedPictureWash {
    /// How much of its box a picture paints for its shape to be the one to wash. Less, and it
    /// is a drawing on a clear ground (an outlined bubble, a note mark): a wash of its strokes
    /// alone would hardly show, so it keeps the box.
    private static let leastPaintedShare = 0.6

    /// `color` in the shape `picture` paints, to be stretched over where it is drawn; nil when
    /// the picture has no shape to follow.
    /// - Parameter pixelSize: The pixels the picture is drawn at. Its shape is read at that
    ///   size, or at its own when that is smaller.
    static func image(over picture: PlatformImage, pixelSize: CGSize, color: CGColor) -> CGImage? {
        guard let bitmap = picture.platformCGImage, picture.imageOrientation == .up else { return nil }
        let width = min(bitmap.width, Int(pixelSize.width.rounded(.up)))
        let height = min(bitmap.height, Int(pixelSize.height.rounded(.up)))
        guard width > 0, height > 0 else { return nil }
        let box = CGRect(x: 0, y: 0, width: width, height: height)

        var shape = [UInt8](repeating: 0, count: width * height)
        let isRead = shape.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return false }
            context.draw(bitmap, in: box)
            return true
        }
        guard isRead else { return nil }

        var counts = [Int](repeating: 0, count: 256)
        for alpha in shape { counts[Int(alpha)] += 1 }
        guard Double(shape.count - counts[0]) >= leastPaintedShare * Double(shape.count),
              let plate = (1...255).max(by: { counts[$0] < counts[$1] }) else { return nil }
        // A card's plate is often see-through (a quarter white). What is painted as strongly as
        // the plate takes the whole wash, and the plate's softened edge its part of it.
        let strength = (0...255).map { UInt8(min($0 * 255 / plate, 255)) }
        for index in shape.indices { shape[index] = strength[Int(shape[index])] }

        guard let provider = CGDataProvider(data: Data(shape) as CFData),
              let mask = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                                 space: CGColorSpaceCreateDeviceGray(),
                                 bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                 provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.clip(to: box, mask: mask)
        context.setFillColor(color)
        context.fill(box)
        return context.makeImage()
    }
}
