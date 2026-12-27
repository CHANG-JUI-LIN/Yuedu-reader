//
//  PlatformFont+UIKitNames.swift
//  yuedu app
//
//  The installed fonts by family, under the names `UIFont` gives them, from Core Text: on the Mac
//  `NSFont` has no such list.
//

#if canImport(AppKit) && !canImport(UIKit)
import AppKit

extension NSFont {
    nonisolated static var familyNames: [String] {
        CTFontManagerCopyAvailableFontFamilyNames() as? [String] ?? []
    }

    /// The PostScript names of the family's faces; empty when it is not installed.
    nonisolated static func fontNames(forFamilyName family: String) -> [String] {
        let descriptor = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: family] as CFDictionary)
        let faces = CTFontDescriptorCreateMatchingFontDescriptors(
            descriptor, NSSet(object: kCTFontFamilyNameAttribute) as CFSet) as? [CTFontDescriptor] ?? []
        return faces.compactMap { CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String }
    }
}
#endif
