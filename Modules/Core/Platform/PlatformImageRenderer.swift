//
//  PlatformImageRenderer.swift
//  yuedu app
//
//  Drawing into a new bitmap: `UIGraphicsImageRenderer` on iOS, YueduCoreText's flipped bitmap
//  context on the Mac. Either way the origin is the top left, and UIKit's or AppKit's own drawing
//  (`setFill()`, images, strings) goes to the same context as the one passed in.
//

import CoreGraphics
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
import YueduCoreText
#endif

enum PlatformImageRenderer {
    /// `scale` is pixels per point; nil is the device's own.
    nonisolated static func image(size: CGSize, scale: CGFloat? = nil, opaque: Bool = false,
                                  draw: (CGContext) -> Void) -> PlatformImage {
        #if canImport(UIKit)
        let format = UIGraphicsImageRendererFormat()
        if let scale { format.scale = scale }
        format.opaque = opaque
        return UIGraphicsImageRenderer(size: size, format: format).image { draw($0.cgContext) }
        #else
        PlatformGraphics.image(size: size, scale: scale, opaque: opaque) {
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            draw(context)
        }
        #endif
    }
}
