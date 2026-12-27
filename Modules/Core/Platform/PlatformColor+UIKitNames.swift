//
//  PlatformColor+UIKitNames.swift
//  yuedu app
//
//  The system colours shared code names as UIKit does, as the Mac's own: text and separators are
//  AppKit's, a page is the white (or near black) of a Mac window's content, and what sits on a
//  grouped page is a card on the window's grey.
//

#if canImport(AppKit) && !canImport(UIKit)
import AppKit

extension NSColor {
    static var label: NSColor { .labelColor }
    static var secondaryLabel: NSColor { .secondaryLabelColor }
    static var tertiaryLabel: NSColor { .tertiaryLabelColor }
    static var quaternaryLabel: NSColor { .quaternaryLabelColor }
    static var placeholderText: NSColor { .placeholderTextColor }
    static var link: NSColor { .linkColor }
    static var separator: NSColor { .separatorColor }
    static var opaqueSeparator: NSColor { .gridColor }
    static var tintColor: NSColor { .controlAccentColor }

    static var systemBackground: NSColor { .textBackgroundColor }
    static var secondarySystemBackground: NSColor { .windowBackgroundColor }
    static var tertiarySystemBackground: NSColor { .controlBackgroundColor }
    static var systemGroupedBackground: NSColor { .windowBackgroundColor }
    static var secondarySystemGroupedBackground: NSColor { .controlBackgroundColor }
    static var tertiarySystemGroupedBackground: NSColor { .windowBackgroundColor }

    // AppKit has one system grey; these are iOS's lighter ones.
    static let systemGray2 = grey(light: 0xAEAEB2, dark: 0x636366)
    static let systemGray3 = grey(light: 0xC7C7CC, dark: 0x48484A)
    static let systemGray4 = grey(light: 0xD1D1D6, dark: 0x3A3A3C)
    static let systemGray5 = grey(light: 0xE5E5EA, dark: 0x2C2C2E)
    static let systemGray6 = grey(light: 0xF2F2F7, dark: 0x1C1C1E)

    private static func grey(light: UInt32, dark: UInt32) -> NSColor {
        NSColor { $0.userInterfaceStyle == .dark ? NSColor(rgbHex: dark) : NSColor(rgbHex: light) }
    }
}
#endif
