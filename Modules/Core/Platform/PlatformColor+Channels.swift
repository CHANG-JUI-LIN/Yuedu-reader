//
//  PlatformColor+Channels.swift
//  yuedu app
//
//  A colour's channels as numbers. UIKit's `getRed` and `getHue` convert the colour and say when
//  they cannot; AppKit's raise an exception for a colour outside an RGB space (a system or grey
//  one), so it is converted first there.
//

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

extension PlatformColor {
    /// `getRed(_:green:blue:alpha:)`: false, leaving the numbers alone, for a colour with none.
    @discardableResult
    nonisolated func readRGBA(_ red: inout CGFloat, green: inout CGFloat, blue: inout CGFloat, alpha: inout CGFloat) -> Bool {
        #if canImport(UIKit)
        return getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        #else
        guard let rgb = usingColorSpace(.extendedSRGB) else { return false }
        rgb.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return true
        #endif
    }

    /// `getHue(_:saturation:brightness:alpha:)`: false, leaving the numbers alone, for a colour with none.
    @discardableResult
    nonisolated func readHSBA(_ hue: inout CGFloat, saturation: inout CGFloat, brightness: inout CGFloat,
                              alpha: inout CGFloat) -> Bool {
        #if canImport(UIKit)
        return getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        #else
        guard let rgb = usingColorSpace(.sRGB) else { return false }
        rgb.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        return true
        #endif
    }
}
