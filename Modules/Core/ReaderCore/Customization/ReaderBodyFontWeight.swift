#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// 字重 of the reader's body text (FB-71), on the CSS scale: 100 thinnest, 400 regular,
/// 700 bold, 900 heaviest.
///
/// The 粗體 flag (`isBold`) stays what themes, 排版生效範圍, reading styles and layout presets
/// carry; this weight refines it. The flag decides which side of bold the text is on and the
/// weight picks the step inside that side, so a theme that turns 粗體 on or off still wins
/// over a weight chosen before it.
enum ReaderBodyFontWeight {
    static let range: ClosedRange<Int> = 100...900
    static let step = 100
    static let regular = 400
    static let bold = 700

    static func clamped(_ weight: Int) -> Int {
        let rounded = Int((Double(weight) / Double(step)).rounded()) * step
        return min(max(rounded, range.lowerBound), range.upperBound)
    }

    /// The weight the body is laid out at, from the stored weight and the 粗體 flag.
    static func effective(weight: Int, isBold: Bool) -> Int {
        let weight = clamped(weight)
        if isBold { return max(weight, bold) }
        // A stored bold weight with the flag off is a weight a theme or scope has since
        // turned 粗體 off over: regular, as the flag says.
        return weight >= bold ? regular : weight
    }

    /// The 粗體 flag that goes with a weight picked in 字重.
    static func isBold(_ weight: Int) -> Bool {
        clamped(weight) >= bold
    }

    /// Moves a weight the layout engines resolve a face at by the reader's 字重. The engines
    /// already ask for at least 700 when the body is bold (`isBold` passed as
    /// `bodyWeight >= 600`), so the shift starts from what they assumed: 700 for a bold body,
    /// 400 otherwise. Authored weights keep their distance from the body: a `<b>` in a light
    /// body stays heavier than the text around it.
    static func shifted(_ weight: Int, body bodyWeight: Int) -> Int {
        let body = clamped(bodyWeight)
        guard body != regular else { return weight }
        let assumed = body >= 600 ? bold : regular
        return min(max(weight - assumed + body, range.lowerBound), range.upperBound)
    }

    static func uiFontWeight(_ weight: Int) -> PlatformFont.Weight {
        switch clamped(weight) {
        case 100: return .ultraLight
        case 200: return .thin
        case 300: return .light
        case 500: return .medium
        case 600: return .semibold
        case 700: return .bold
        case 800: return .heavy
        case 900: return .black
        default: return .regular
        }
    }

    /// Localization key naming a weight, shown beside its number.
    static func nameKey(_ weight: Int) -> String {
        switch clamped(weight) {
        case 100: return "BodyFontWeight.100"
        case 200: return "BodyFontWeight.200"
        case 300: return "BodyFontWeight.300"
        case 500: return "BodyFontWeight.500"
        case 600: return "BodyFontWeight.600"
        case 700: return "BodyFontWeight.700"
        case 800: return "BodyFontWeight.800"
        case 900: return "BodyFontWeight.900"
        default: return "BodyFontWeight.400"
        }
    }
}
