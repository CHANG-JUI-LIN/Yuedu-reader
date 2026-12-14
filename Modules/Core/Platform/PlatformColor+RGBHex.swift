//
//  PlatformColor+RGBHex.swift
//  yuedu app
//
//  Colours the settings store as 0xRRGGBB (reader text, chapter titles, highlights, dialogue
//  bubbles) become an opaque sRGB colour here, on both platforms.
//

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

extension PlatformColor {
    nonisolated convenience init(rgbHex: UInt32) {
        let red = CGFloat((rgbHex >> 16) & 0xFF) / 255
        let green = CGFloat((rgbHex >> 8) & 0xFF) / 255
        let blue = CGFloat(rgbHex & 0xFF) / 255
        #if canImport(UIKit)
        self.init(red: red, green: green, blue: blue, alpha: 1)
        #else
        self.init(srgbRed: red, green: green, blue: blue, alpha: 1)
        #endif
    }
}
