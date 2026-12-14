//
//  PlatformFont+LineHeight.swift
//  yuedu app
//
//  `lineHeight` on the Mac, the name `UIFont` gives it on iOS, so the reader's bar and
//  layout metrics read the same property on both platforms.
//

#if canImport(AppKit) && !canImport(UIKit)
import AppKit

extension NSFont {
    /// Ascender to descender plus leading: what `UIFont.lineHeight` measures.
    var lineHeight: CGFloat { ascender - descender + leading }
}
#endif
