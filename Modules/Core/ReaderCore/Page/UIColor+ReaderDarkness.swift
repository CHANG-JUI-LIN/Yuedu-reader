#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

extension PlatformColor {
    /// Luminance-based dark test of a reading background: the chapter title's light or dark
    /// template, and whether review cards and bubbles are drawn for night
    /// (`CommentBubbleSVGRecognizer.isNightPage`).
    var yd_isDark: Bool {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        return (0.299 * r + 0.587 * g + 0.114 * b) < 0.5
    }
}
