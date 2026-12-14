import YueduCoreText
import CoreText
import UIKit

enum UserReaderFontResolver {
    /// Reader policy applied before EPUB measurement, not an author CSS mutation.
    /// Nil/unavailable selections leave the publication resolver in control.
    static func epubOverride(postScriptName: String?, size: CGFloat, weight: Int, italic: Bool) -> UIFont? {
        guard let postScriptName, let base = UIFont(name: postScriptName, size: size) else { return nil }
        var font = weight == ReaderBodyFontWeight.regular ? base : weightedBodyFont(base, size: size, weight: weight)
        if italic && !font.fontDescriptor.symbolicTraits.contains(.traitItalic) {
            var traits = font.fontDescriptor.symbolicTraits
            traits.insert(.traitItalic)
            if let descriptor = font.fontDescriptor.withSymbolicTraits(traits) {
                font = preservingFamily(font, resolved: UIFont(descriptor: descriptor, size: size))
            }
            if !font.fontDescriptor.symbolicTraits.contains(.traitItalic) {
                font = HTMLAttributedStringBuilder.synthesizedObliqueFont(from: font)
            }
        }
        return font
    }

    /// A negative stroke width fills the glyph and expands its outline. CoreText
    /// interprets the value as a percentage of the point size, so this scales
    /// with the reader font without changing line metrics.
    private static let syntheticBoldStrokeWidth = -2.5 as NSNumber

    /// Read from `GlobalSettingsSnapshot.current`, so chapter building can call it off main. A view
    /// that must redraw when the font changes reads `GlobalSettings.selectedReaderFontPostScript`
    /// through `postScriptName(_:)` instead.
    static var selectedPostScriptName: String? {
        postScriptName(GlobalSettingsSnapshot.current.selectedReaderFontPostScript)
    }

    /// The stored selection as a font name: an empty one means the system font.
    static func postScriptName(_ selection: String?) -> String? {
        guard let selection, !selection.isEmpty else { return nil }
        return selection
    }

    static func bodyFont(size: CGFloat, isBold: Bool = false) -> UIFont {
        let baseFont = selectedFont(size: size) ?? UIFont.systemFont(ofSize: size)
        if bodyBoldRequested(isBold: isBold) {
            return boldVersion(of: baseFont, size: size)
        }
        return baseFont
    }

    /// The body face at the reader's 字重, and the attributes that thicken it where the font
    /// has no face that heavy. The system font has every weight; a selected font takes its
    /// `wght` axis when it is variable, else the nearest face its family has. A static font
    /// with no heavier face is thickened by the synthetic-bold offset, scaled to the weight
    /// asked for: 700 draws the offset bold has always drawn, 500 a third of it. A weight
    /// lighter than the font's lightest face stays at that face; a static font can't be thinned.
    static func bodyFace(size: CGFloat, weight: Int) -> (font: UIFont, syntheticAttributes: [NSAttributedString.Key: Any]) {
        guard let base = selectedFont(size: size) else {
            return (UIFont.systemFont(ofSize: size, weight: ReaderBodyFontWeight.uiFontWeight(weight)), [:])
        }
        guard weight != ReaderBodyFontWeight.regular else { return (base, [:]) }
        let font = weightedBodyFont(base, size: size, weight: weight)
        guard weight > ReaderBodyFontWeight.regular,
              font.fontName == base.fontName,
              !supportsVariableWeight(font)
        else { return (font, [:]) }
        let scale = CGFloat(weight - ReaderBodyFontWeight.regular)
            / CGFloat(ReaderBodyFontWeight.bold - ReaderBodyFontWeight.regular)
        return (font, [BrowserTextAttributes.syntheticBoldOffset: font.pointSize / 36 * scale as NSNumber])
    }

    /// `font` at a CSS `weight`: its `wght` axis when it has one, else the face its family
    /// has nearest that weight.
    static func weightedBodyFont(_ font: UIFont, size: CGFloat, weight: Int) -> UIFont {
        if let variable = variableWeightFont(font, size: size, weight: weight) {
            return variable
        }
        return weightedFont(font, size: size, weight: ReaderBodyFontWeight.uiFontWeight(weight))
    }

    private static func variableWeightFont(_ font: UIFont, size: CGFloat, weight: Int) -> UIFont? {
        guard let axes = CTFontCopyVariationAxes(font as CTFont) as? [[CFString: Any]],
              let axis = axes.first(where: { ($0[kCTFontVariationAxisIdentifierKey] as? NSNumber)?.uint32Value == wghtAxisTag })
        else { return nil }
        let minimum = (axis[kCTFontVariationAxisMinimumValueKey] as? NSNumber)?.doubleValue ?? Double(ReaderBodyFontWeight.range.lowerBound)
        let maximum = (axis[kCTFontVariationAxisMaximumValueKey] as? NSNumber)?.doubleValue ?? Double(ReaderBodyFontWeight.range.upperBound)
        let value = min(max(Double(weight), minimum), maximum)
        let descriptor = font.fontDescriptor.addingAttributes([
            UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): [NSNumber(value: wghtAxisTag): value]
        ])
        return UIFont(descriptor: descriptor, size: size)
    }

    /// OpenType `wght` as the four-character tag CoreText keys variation axes by.
    private static let wghtAxisTag: UInt32 = 0x7767_6874

    static func bodyBoldRequested(isBold: Bool) -> Bool {
        // The render snapshot is authoritative. ReaderConfig persists to global
        // settings later, so OR-ing that older value makes bold impossible to turn off.
        isBold
    }

    /// Returns the only extra attributed-string attributes required to render a
    /// requested bold face. The stroke is deliberately limited to fonts that
    /// have neither a native bold trait nor a variable-weight axis; regular-only
    /// custom fonts otherwise keep returning their unchanged Regular face from
    /// `UIFontDescriptor`, which is why the old "synthetic" bold was invisible.
    /// This compatibility path can be removed once CoreText exposes a real
    /// emboldening transform for static fonts.
    static func syntheticBoldAttributes(for font: UIFont, isBoldRequested: Bool) -> [NSAttributedString.Key: Any] { FontTraits.syntheticBoldAttributes(for: font, isBoldRequested: isBoldRequested) }

    /// Font for the in-content chapter title.
    /// - Parameters:
    ///   - weight: explicit title weight (no longer always bold).
    ///   - postScriptName: per-segment font override; `nil` follows the reader
    ///     font (or system font when none is selected).
    static func titleFont(size: CGFloat, weight: ChapterTitleWeight, postScriptName: String?) -> UIFont {
        namedFont(
            size: size,
            weight: weight.uiFontWeight,
            postScriptName: postScriptName ?? selectedPostScriptName
        )
    }

    /// `postScriptName` at `weight`, for text that picks its own face rather than
    /// inheriting the body's — chapter titles and the 頁眉／頁腳 (FB-126). A family with
    /// no face at that weight keeps the face it has (`weightedFont`). Nil, or a name no
    /// registered font answers to (an imported font deleted since, or a preset from a
    /// device that had it), is the system font.
    static func namedFont(size: CGFloat, weight: UIFont.Weight, postScriptName: String?) -> UIFont {
        let baseFont: UIFont
        if let postScriptName, let named = UIFont(name: postScriptName, size: size) {
            baseFont = named
        } else {
            baseFont = UIFont.systemFont(ofSize: size, weight: weight)
        }
        return weightedFont(baseFont, size: size, weight: weight)
    }

    private static func selectedFont(size: CGFloat) -> UIFont? {
        guard let postScriptName = selectedPostScriptName else { return nil }
        return UIFont(name: postScriptName, size: size)
    }

    /// Coerce `font` to `weight`. Uses the weight trait so system and most named
    /// fonts pick their matching face; for bold-ish weights also requests the
    /// bold symbolic trait so families that only expose bold via `traitBold`
    /// (not a weight axis) still resolve, and synthesises otherwise.
    private static func weightedFont(_ font: UIFont, size: CGFloat, weight: UIFont.Weight) -> UIFont {
        var descriptor = font.fontDescriptor.addingAttributes([
            .traits: [UIFontDescriptor.TraitKey.weight: weight]
        ])
        if weight.rawValue >= UIFont.Weight.semibold.rawValue,
           let boldDescriptor = descriptor.withSymbolicTraits(.traitBold) {
            descriptor = boldDescriptor
        }
        return preservingFamily(font, resolved: UIFont(descriptor: descriptor, size: size))
    }

    static func boldVersion(of font: UIFont, size: CGFloat) -> UIFont { FontTraits.boldVersion(of: font, size: size) }

    /// Descriptor matching is allowed to leave the requested family: asking a
    /// Regular-only imported font for a Bold/weighted face returns a *system*
    /// face instead. That silently discarded the user's chosen font — the title
    /// simply kept looking like the system font no matter what was picked, since
    /// the chapter title's default weight is `.bold`. Keep the family the user
    /// selected; the missing weight is covered by `syntheticBoldAttributes`,
    /// which is exactly how the body text already handles Regular-only fonts.
    private static func preservingFamily(_ requested: UIFont, resolved: UIFont) -> UIFont {
        resolved.familyName == requested.familyName ? resolved : requested
    }

    private static func supportsVariableWeight(_ font: UIFont) -> Bool {
        guard let axes = CTFontCopyVariationAxes(font as CTFont) as? [[CFString: Any]] else {
            return false
        }
        return axes.contains { axis in
            guard let identifier = axis[kCTFontVariationAxisIdentifierKey] as? NSNumber else {
                return false
            }
            // OpenType `wght` is encoded as the four-character tag 0x77676874.
            return identifier.uint32Value == wghtAxisTag
        }
    }
}
