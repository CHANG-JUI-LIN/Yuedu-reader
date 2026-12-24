import CoreText
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreText
import YueduCoreTextTypography

/// Resolves the one style both bars share into a concrete font and colour.
///
/// One typeface, size and weight for the whole row — a bar is a single row of small
/// type, and a face per field would only produce ransom-note rows. The face is the
/// system font unless the reader picks 跟隨正文 or one of their installed reading
/// fonts (FB-126); size and weight apply to whichever it is.
enum ReaderBarStyleResolver {
    /// - Parameter bodyFontPostScriptName: the reading font as the reader stores it
    ///   (`UserReaderFontResolver.postScriptName`), nil for the system font. Passed
    ///   in rather than read here so the bars rebuild when it changes.
    static func resolve(
        _ style: ReaderBarStyle,
        readerTextColor: PlatformColor,
        userInterfaceStyle: PlatformInterfaceStyle,
        bodyFontPostScriptName: String? = nil
    ) -> ReaderOverlayResolvedStyle {
        let normalized = style.normalized
        let size = CGFloat(normalized.fontSize)
        let weight = uiFontWeight(normalized.weight)
        let font = Self.font(
            normalized.font,
            size: size,
            weight: weight,
            bodyFontPostScriptName: bodyFontPostScriptName
        )

        let color: PlatformColor
        switch normalized.color.source {
        case .readerText:
            color = readerTextColor
        case .custom:
            let hex = userInterfaceStyle == .dark
                ? normalized.color.darkHexRGBA : normalized.color.hexRGBA
            color = hex.map(Self.color(hexRGBA:)) ?? readerTextColor
        }

        return ReaderOverlayResolvedStyle(
            font: font,
            // Resolve before Core Graphics drawing and battery rasterization;
            // their ambient appearance can differ from the reader theme.
            color: color.resolved(for: userInterfaceStyle),
            opacity: normalized.opacity,
            syntheticBoldOffset: normalized.font.source == .system
                ? 0
                : syntheticBoldOffset(for: font, weight: weight)
        )
    }

    /// `.system` is exactly the font the bars drew before the option existed.
    ///
    /// Any other face goes through `UserReaderFontResolver.namedFont` — the path chapter
    /// titles take — and asks for tabular figures, so the clock, page number and battery
    /// percentage hold their width as their digits change. A face without them (most CJK
    /// fonts, PingFang included) ignores the request and keeps its own digits.
    static func font(
        _ reference: ReaderBarFontReference,
        size: CGFloat,
        weight: PlatformFont.Weight,
        bodyFontPostScriptName: String?
    ) -> PlatformFont {
        let postScriptName: String?
        switch reference.normalized.source {
        case .system:
            return PlatformFont.systemFont(ofSize: size, weight: weight)
        case .followsBody:
            postScriptName = bodyFontPostScriptName
        case .custom:
            postScriptName = reference.normalized.postScriptName
        }
        let face = UserReaderFontResolver.namedFont(size: size, weight: weight, postScriptName: postScriptName)
        let tabular = face.fontDescriptor.addingAttributes([
            .featureSettings: [[
                featureType: kNumberSpacingType,
                featureSelector: kMonospacedNumbersSelector,
            ]]
        ])
        return PlatformFont.resolving(tabular, size: size)
    }

    #if canImport(UIKit)
    private static let featureType = PlatformFontDescriptor.FeatureKey.type
    private static let featureSelector = PlatformFontDescriptor.FeatureKey.selector
    #else
    private static let featureType = PlatformFontDescriptor.FeatureKey.typeIdentifier
    private static let featureSelector = PlatformFontDescriptor.FeatureKey.selectorIdentifier
    #endif

    /// 半粗／粗 on a reading font with no bold face — most imported CJK fonts — would
    /// otherwise draw Regular. The body text thickens those with a second, offset draw
    /// (`FontTraits.syntheticBoldAttributes`); the bars ask the same question and get
    /// the same offset, so a bar in the reading font is as bold as bold body text.
    private static func syntheticBoldOffset(for font: PlatformFont, weight: PlatformFont.Weight) -> CGFloat {
        let attributes = UserReaderFontResolver.syntheticBoldAttributes(
            for: font,
            isBoldRequested: weight.rawValue >= PlatformFont.Weight.semibold.rawValue
        )
        let offset = attributes[BrowserTextAttributes.syntheticBoldOffset] as? NSNumber
        return CGFloat(offset?.doubleValue ?? 0)
    }

    private static func uiFontWeight(_ value: ReaderOverlayFontWeight) -> PlatformFont.Weight {
        switch value {
        case .light: .light
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        }
    }

    private static func color(hexRGBA value: UInt32) -> PlatformColor {
        PlatformColor(rgbHex: value >> 8).withAlphaComponent(CGFloat(value & 0xFF) / 255)
    }
}
