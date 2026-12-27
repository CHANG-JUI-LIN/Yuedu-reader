//
//  PlatformTraits.swift
//  yuedu app
//
//  What a dynamic colour asks about where it is drawn: `UITraitCollection` on iOS, and the parts of
//  it the app reads on the Mac, taken from the `NSAppearance` in effect.
//

#if canImport(UIKit)
import UIKit

typealias PlatformTraits = UITraitCollection

extension UITraitCollection {
    /// These traits in light or in dark.
    func with(_ style: UIUserInterfaceStyle) -> UITraitCollection {
        modifyingTraits { $0.userInterfaceStyle = style }
    }
}

extension UIView {
    var platformTraits: PlatformTraits { traitCollection }
}
#elseif canImport(AppKit)
import AppKit

struct PlatformTraits {
    enum Contrast { case normal, high }

    var userInterfaceStyle: PlatformInterfaceStyle
    var accessibilityContrast: Contrast = .normal
    /// Themes set by hand (`AppThemesTrait`); nil for the ones the app wears.
    var themes: ActiveAppThemes?

    init(userInterfaceStyle: PlatformInterfaceStyle) {
        self.userInterfaceStyle = userInterfaceStyle
    }

    /// The traits being drawn in, with `change` made to them.
    init(_ change: (inout PlatformTraits) -> Void) {
        self = .current
        change(&self)
    }

    init(_ appearance: NSAppearance) {
        let match = appearance.bestMatch(from: [
            .aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
        ])
        userInterfaceStyle = match == .darkAqua || match == .accessibilityHighContrastDarkAqua ? .dark : .light
        accessibilityContrast = match == .accessibilityHighContrastAqua
            || match == .accessibilityHighContrastDarkAqua ? .high : .normal
    }

    /// These traits in light or in dark.
    func with(_ style: PlatformInterfaceStyle) -> PlatformTraits {
        var traits = self
        traits.userInterfaceStyle = style
        return traits
    }

    /// The appearance being drawn in, else the app's own.
    static var current: PlatformTraits { PlatformTraits(NSAppearance.currentDrawing()) }
}

extension NSView {
    var platformTraits: PlatformTraits { PlatformTraits(effectiveAppearance) }
}

extension NSColor {
    /// A colour worked out for the appearance it is drawn in, as `UIColor(dynamicProvider:)`.
    convenience init(dynamicProvider: @escaping @Sendable (PlatformTraits) -> NSColor) {
        self.init(name: nil) { dynamicProvider(PlatformTraits($0)) }
    }

    func resolvedColor(with traits: PlatformTraits) -> NSColor {
        resolved(for: traits.userInterfaceStyle)
    }
}
#endif
