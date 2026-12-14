//
//  PlatformEdgeInsets+Equatable.swift
//  yuedu app
//
//  `NSEdgeInsets` compared field by field, as `UIEdgeInsets` is, so value types that hold
//  insets (`ReaderRenderSettings`) stay Equatable on the Mac.
//

#if canImport(AppKit) && !canImport(UIKit)
import AppKit

extension NSEdgeInsets: @retroactive Equatable {
    public static func == (lhs: NSEdgeInsets, rhs: NSEdgeInsets) -> Bool {
        lhs.top == rhs.top && lhs.left == rhs.left && lhs.bottom == rhs.bottom && lhs.right == rhs.right
    }
}
#endif
