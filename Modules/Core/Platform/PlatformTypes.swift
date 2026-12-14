//
//  PlatformTypes.swift
//  yuedu app
//
//  One name for each UIKit/AppKit value type that platform-neutral code uses, so the same
//  source compiles into the iOS app and the native macOS app. Shared code (the CoreText
//  engine, parsers, services) spells these names; `#if os(iOS)` stays around behaviour that
//  only exists on iOS. Plan: Technotes/MacAppPlan-2026-12-14.md.
//

#if canImport(UIKit)
import UIKit

typealias PlatformColor = UIColor
typealias PlatformFont = UIFont
typealias PlatformFontDescriptor = UIFontDescriptor
typealias PlatformImage = UIImage
typealias PlatformBezierPath = UIBezierPath
typealias PlatformEdgeInsets = UIEdgeInsets
#elseif canImport(AppKit)
import AppKit

typealias PlatformColor = NSColor
typealias PlatformFont = NSFont
typealias PlatformFontDescriptor = NSFontDescriptor
typealias PlatformImage = NSImage
typealias PlatformBezierPath = NSBezierPath
typealias PlatformEdgeInsets = NSEdgeInsets
#endif
