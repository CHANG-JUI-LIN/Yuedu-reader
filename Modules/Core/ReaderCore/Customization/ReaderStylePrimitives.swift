import CoreGraphics
import Foundation

struct ReaderStyleNormalizedRect: Codable, Equatable, Sendable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    init(x: Double, y: Double, width: Double, height: Double) {
        self.x = Self.unit(x, fallback: 0)
        self.y = Self.unit(y, fallback: 0)
        self.width = Self.unit(width, fallback: 0.1)
        self.height = Self.unit(height, fallback: 0.1)
    }

    init(rect: CGRect, in canvas: CGRect) {
        guard canvas.width.isFinite, canvas.height.isFinite,
              canvas.width > 0, canvas.height > 0 else {
            self.init(x: 0, y: 0, width: 0.1, height: 0.1)
            return
        }
        self.init(
            x: (rect.minX - canvas.minX) / canvas.width,
            y: (rect.minY - canvas.minY) / canvas.height,
            width: rect.width / canvas.width,
            height: rect.height / canvas.height
        )
    }

    func denormalized(in canvas: CGRect) -> CGRect {
        CGRect(
            x: canvas.minX + canvas.width * x,
            y: canvas.minY + canvas.height * y,
            width: canvas.width * width,
            height: canvas.height * height
        )
    }

    private static func unit(_ value: Double, fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return min(max(value, 0), 1)
    }
}

struct ReaderStyleRotation: Codable, Equatable, Sendable {
    var degrees: Double

    init(degrees: Double) {
        guard degrees.isFinite else {
            self.degrees = 0
            return
        }
        let wrapped = degrees.truncatingRemainder(dividingBy: 360)
        self.degrees = wrapped > 180 ? wrapped - 360 : (wrapped < -180 ? wrapped + 360 : wrapped)
    }
}

enum ReaderStyleAppearance: String, Codable, CaseIterable, Sendable {
    case light
    case dark
}

struct ReaderStyleAppearanceValue<Value: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
    var light: Value
    var dark: Value

    func resolve(for appearance: ReaderStyleAppearance) -> Value {
        appearance == .light ? light : dark
    }
}

struct ReaderStyleEdges: Codable, Equatable, Sendable {
    var top: Double
    var leading: Double
    var bottom: Double
    var trailing: Double

    init(top: Double = 0, leading: Double = 0, bottom: Double = 0, trailing: Double = 0) {
        self.top = Self.finite(top)
        self.leading = Self.finite(leading)
        self.bottom = Self.finite(bottom)
        self.trailing = Self.finite(trailing)
    }

    private static func finite(_ value: Double) -> Double {
        value.isFinite ? value : 0
    }
}

struct ReaderStyleBorder: Codable, Equatable, Sendable {
    var width: Double
    var colorHex: UInt32

    init(width: Double = 0, colorHex: UInt32 = 0) {
        self.width = width.isFinite ? max(0, width) : 0
        self.colorHex = colorHex & 0xFFFFFF
    }
}

struct ReaderStyleShadow: Codable, Equatable, Sendable {
    var colorHex: UInt32
    var radius: Double
    var x: Double
    var y: Double

    init(colorHex: UInt32, radius: Double, x: Double, y: Double) {
        self.colorHex = colorHex & 0xFFFFFF
        self.radius = radius.isFinite ? max(0, radius) : 0
        self.x = x.isFinite ? x : 0
        self.y = y.isFinite ? y : 0
    }
}

struct ReaderStyleGradientStop: Codable, Equatable, Sendable {
    var colorHex: UInt32
    var location: Double

    init(colorHex: UInt32, location: Double) {
        self.colorHex = colorHex & 0xFFFFFF
        self.location = location.isFinite ? min(max(location, 0), 1) : 0
    }
}

struct ReaderStyleGradient: Codable, Equatable, Sendable {
    var angleDegrees: Double
    var stops: [ReaderStyleGradientStop]

    init(angleDegrees: Double, stops: [ReaderStyleGradientStop]) {
        self.angleDegrees = angleDegrees.isFinite ? angleDegrees : 0
        self.stops = stops
    }

    /// The colour at `progress` (0...1) along the stops, mixed channel by channel as
    /// `CGGradient` mixes them in device RGB, so text coloured from this matches a box
    /// filled with the same gradient.
    func colorHex(at progress: Double) -> UInt32? {
        let sorted = stops.sorted { $0.location < $1.location }
        guard let first = sorted.first, let last = sorted.last else { return nil }
        let position = progress.isFinite ? min(max(progress, 0), 1) : 0
        if position <= first.location { return first.colorHex }
        if position >= last.location { return last.colorHex }
        for (lower, upper) in zip(sorted, sorted.dropFirst()) where position <= upper.location {
            let span = upper.location - lower.location
            guard span > 0 else { return upper.colorHex }
            let fraction = (position - lower.location) / span
            func channel(_ shift: UInt32) -> UInt32 {
                let from = Double((lower.colorHex >> shift) & 0xFF)
                let to = Double((upper.colorHex >> shift) & 0xFF)
                return UInt32((from + (to - from) * fraction).rounded())
            }
            return (channel(16) << 16) | (channel(8) << 8) | channel(0)
        }
        return last.colorHex
    }
}

enum ReaderStyleImageContentMode: String, Codable, CaseIterable, Sendable {
    case fill
    case fit
    case tile
    case stretch
}

/// Nine-slice cap insets, as a **fraction of the image's own size**: the asset
/// store downsamples large artwork, so pixel insets recorded at import would
/// point at the wrong band once the file shrank.
struct ReaderStyleImageSlices: Codable, Equatable, Sendable {
    var top: Double
    var right: Double
    var bottom: Double
    var left: Double

    init(top: Double, right: Double, bottom: Double, left: Double) {
        self.top = Self.unit(top)
        self.right = Self.unit(right)
        self.bottom = Self.unit(bottom)
        self.left = Self.unit(left)
    }

    /// Insets in pixels of an image of `size`.
    init?(pixelsTop top: Double, right: Double, bottom: Double, left: Double, of size: CGSize) {
        guard size.width > 0, size.height > 0,
              [top, right, bottom, left].allSatisfy({ $0.isFinite && $0 >= 0 }) else { return nil }
        self.init(
            top: top / size.height,
            right: right / size.width,
            bottom: bottom / size.height,
            left: left / size.width
        )
    }

    private static func unit(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, 0), 1)
    }
}

struct ReaderStyleImagePresentation: Codable, Equatable, Sendable {
    var assetID: UUID
    var contentMode: ReaderStyleImageContentMode
    var focalX: Double
    var focalY: Double
    var opacity: Double
    /// When set, the image is drawn as a nine-slice frame and `contentMode` is not
    /// used. Optional, not a content-mode case: reading settings sync to older builds,
    /// which would fail to decode the whole configuration on an unknown enum case but
    /// simply draw a stretched image when this field is missing.
    var nineSlice: ReaderStyleImageSlices?

    init(
        assetID: UUID,
        contentMode: ReaderStyleImageContentMode = .fill,
        focalX: Double = 0.5,
        focalY: Double = 0.5,
        opacity: Double = 1,
        nineSlice: ReaderStyleImageSlices? = nil
    ) {
        self.assetID = assetID
        self.contentMode = contentMode
        self.focalX = Self.unit(focalX, fallback: 0.5)
        self.focalY = Self.unit(focalY, fallback: 0.5)
        self.opacity = Self.unit(opacity, fallback: 1)
        self.nineSlice = nineSlice
    }

    private static func unit(_ value: Double, fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return min(max(value, 0), 1)
    }
}

struct ReaderStyleTextStyle: Codable, Equatable, Sendable {
    var colorHex: UInt32?
    /// 漸層文字: the colours of a highlighted match from its first character to its last,
    /// each character one colour (`RegexHighlightEngine`). It outranks `colorHex`, which
    /// stays as it was: builds from before this field read the style without it and paint
    /// the plain colour. The stops run along the text in either writing mode; the angle
    /// only says which end they start from. Highlight rules only: a chapter-title layer
    /// draws its text its own way and does not read this.
    var gradient: ReaderStyleGradient?
    var fontPostScriptName: String?
    var fontSize: Double?
    var fontWeight: Int?
    var italic: Bool?
    var letterSpacing: Double?
    var lineHeight: Double?
    var underline: Bool?
    var strikethrough: Bool?

    init(
        colorHex: UInt32? = nil,
        fontPostScriptName: String? = nil,
        fontSize: Double? = nil,
        fontWeight: Int? = nil,
        italic: Bool? = nil,
        letterSpacing: Double? = nil,
        lineHeight: Double? = nil,
        underline: Bool? = nil,
        strikethrough: Bool? = nil,
        gradient: ReaderStyleGradient? = nil
    ) {
        self.colorHex = colorHex.map { $0 & 0xFFFFFF }
        self.gradient = gradient
        self.fontPostScriptName = fontPostScriptName
        self.fontSize = Self.nonnegative(fontSize)
        self.fontWeight = fontWeight.map { min(max($0, 1), 1_000) }
        self.italic = italic
        self.letterSpacing = Self.finite(letterSpacing)
        self.lineHeight = Self.nonnegative(lineHeight)
        self.underline = underline
        self.strikethrough = strikethrough
    }

    /// `gradient` when it has a colour to paint with; one without stops paints nothing,
    /// so `colorHex` stands.
    var effectiveGradient: ReaderStyleGradient? {
        gradient.flatMap { $0.stops.isEmpty ? nil : $0 }
    }

    private static func finite(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return value
    }

    private static func nonnegative(_ value: Double?) -> Double? {
        finite(value).map { max(0, $0) }
    }
}

struct ReaderStyleDecorationStyle: Codable, Equatable, Sendable {
    static let imageOffsetRange: ClosedRange<Double> = -48...48

    var backgroundColorHex: UInt32?
    var backgroundGradient: ReaderStyleGradient?
    var backgroundImage: ReaderStyleImagePresentation?
    // Physical point offsets, independent of the image's crop alignment.
    // Optional fields keep existing style packages at their original position.
    var backgroundImageOffsetX: Double?
    var backgroundImageOffsetY: Double?
    var padding: ReaderStyleEdges?
    var margin: ReaderStyleEdges?
    var visualGap: Double?
    var borders: [ReaderStyleEdge: ReaderStyleBorder]?
    var cornerRadius: Double?
    var shadows: [ReaderStyleShadow]
    var opacity: Double?

    init(
        backgroundColorHex: UInt32? = nil,
        backgroundGradient: ReaderStyleGradient? = nil,
        backgroundImage: ReaderStyleImagePresentation? = nil,
        backgroundImageOffsetX: Double? = nil,
        backgroundImageOffsetY: Double? = nil,
        padding: ReaderStyleEdges? = nil,
        margin: ReaderStyleEdges? = nil,
        visualGap: Double? = nil,
        borders: [ReaderStyleEdge: ReaderStyleBorder]? = nil,
        cornerRadius: Double? = nil,
        shadows: [ReaderStyleShadow] = [],
        opacity: Double? = nil
    ) {
        self.backgroundColorHex = backgroundColorHex.map { $0 & 0xFFFFFF }
        self.backgroundGradient = backgroundGradient
        self.backgroundImage = backgroundImage
        self.backgroundImageOffsetX = backgroundImageOffsetX
        self.backgroundImageOffsetY = backgroundImageOffsetY
        self.padding = padding
        self.margin = margin
        self.visualGap = Self.nonnegative(visualGap)
        self.borders = borders
        self.cornerRadius = Self.nonnegative(cornerRadius)
        self.shadows = shadows
        self.opacity = Self.unit(opacity)
    }

    private static func nonnegative(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return max(0, value)
    }

    private static func unit(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return min(max(value, 0), 1)
    }
}

enum ReaderStyleEdge: String, Codable, CaseIterable, Sendable {
    case top, leading, bottom, trailing
}

struct ReaderStyleRuleStyle: Codable, Equatable, Sendable {
    var text: ReaderStyleTextStyle
    var decoration: ReaderStyleDecorationStyle

    init(
        text: ReaderStyleTextStyle = .init(),
        decoration: ReaderStyleDecorationStyle = .init()
    ) {
        self.text = text
        self.decoration = decoration
    }
}

struct ReaderStyleContrastWarning: Equatable, Sendable {
    var ratio: Double
    let isBlocking = false
}

enum ReaderStyleContrastEvaluator {
    static func warning(
        foregroundHex: UInt32,
        backgroundHex: UInt32
    ) -> ReaderStyleContrastWarning? {
        let lighter = max(luminance(foregroundHex), luminance(backgroundHex))
        let darker = min(luminance(foregroundHex), luminance(backgroundHex))
        let ratio = (lighter + 0.05) / (darker + 0.05)
        return ratio < 4.5 ? ReaderStyleContrastWarning(ratio: ratio) : nil
    }

    private static func luminance(_ hex: UInt32) -> Double {
        let channels = [hex >> 16, hex >> 8, hex].map { Double($0 & 0xFF) / 255 }
        let linear = channels.map { value in
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }
}
