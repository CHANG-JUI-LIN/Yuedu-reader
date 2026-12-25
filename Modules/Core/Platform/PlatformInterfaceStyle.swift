//
//  PlatformInterfaceStyle.swift
//  yuedu app
//
//  Light or dark, under UIKit's name for it, and a colour as it shows in one: what the reader's
//  header and footer are resolved for on both platforms.
//

#if canImport(UIKit)
import UIKit

typealias PlatformInterfaceStyle = UIUserInterfaceStyle

extension PlatformColor {
    func resolved(for style: PlatformInterfaceStyle) -> PlatformColor {
        resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
    }
}
#elseif canImport(AppKit)
import AppKit

enum PlatformInterfaceStyle {
    case light, dark
}

extension PlatformColor {
    /// In sRGB, as CoreGraphics draws it.
    func resolved(for style: PlatformInterfaceStyle) -> PlatformColor {
        var resolved: PlatformColor?
        NSAppearance(named: style == .dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            resolved = usingColorSpace(.sRGB)
        }
        return resolved ?? self
    }
}
#endif
