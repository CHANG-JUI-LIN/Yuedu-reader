//
//  PlatformImage+Drawing.swift
//  yuedu app
//
//  `draw(in:blendMode:alpha:)` on the Mac, the call `UIImage` offers on iOS, so the reader's
//  bar and page drawing is the same source on both platforms. Like UIKit's, it draws into
//  the current graphics context; the reader's page view is flipped, as UIKit's are.
//

#if canImport(AppKit) && !canImport(UIKit)
import AppKit

extension NSImage {
    func draw(in rect: CGRect, blendMode: CGBlendMode, alpha: CGFloat) {
        // The reader draws images only with `.normal`, which AppKit calls `.sourceOver`.
        assert(blendMode == .normal, "only .normal maps to an AppKit compositing operation")
        draw(in: rect, from: .zero, operation: .sourceOver, fraction: alpha,
             respectFlipped: true, hints: nil)
    }

    func draw(at point: CGPoint) {
        draw(in: CGRect(origin: point, size: size), blendMode: .normal, alpha: 1)
    }
}
#endif
