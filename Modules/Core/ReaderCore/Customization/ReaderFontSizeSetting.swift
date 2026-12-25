import CoreGraphics
import Foundation

/// 字體大小: the reader's body size in points, where it is stored and what it may be.
enum ReaderFontSizeSetting {
    static let defaultsKey = "yd_reader_font_size"
    static let defaultValue = 18.0

    /// The one allowed range. Every editor and every importer clamps through this.
    ///
    /// It used to be copied into four places. When the settings stepper's declared range
    /// was widened to 10–40, the separate `min(32, max(12, …))` clamp inside
    /// `ReaderSettingsView.fontSizeBinding` kept squashing each write back into 12–32, so
    /// the control looked frozen at the old bounds. Add new call sites here, never a
    /// fresh literal.
    ///
    /// The ceiling is 60 so low-vision readers can go past iOS's largest accessibility body
    /// size (about 53 pt); the smallest iPhone still fits about five CJK characters a line.
    static let range: ClosedRange<CGFloat> = 10...60

    static func clamped(_ value: CGFloat) -> CGFloat {
        min(range.upperBound, max(range.lowerBound, value))
    }

    /// One step of the panel's smaller and larger buttons: whole points.
    static func stepped(_ value: CGFloat, by delta: CGFloat) -> CGFloat {
        clamped((value + delta).rounded())
    }

    static var stored: Double {
        (UserDefaults.standard.object(forKey: defaultsKey) as? Double) ?? defaultValue
    }

    static func persist(_ value: Double) {
        UserDefaults.standard.set(value, forKey: defaultsKey)
    }
}
