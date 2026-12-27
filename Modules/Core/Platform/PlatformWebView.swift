//
//  PlatformWebView.swift
//  yuedu app
//
//  What a `WKWebView` in the app's own pages is told in different words on iOS and the Mac.
//

import WebKit

extension WKWebView {
    /// Shows the page behind the web view where the document paints nothing.
    func drawsClearBackground() {
        #if canImport(UIKit)
        isOpaque = false
        backgroundColor = .clear
        scrollView.backgroundColor = .clear
        #else
        // `isOpaque` cannot be set on an `NSView`, and WebKit has no public property for it
        // there: this key is the one every Mac app with a clear web view sets.
        setValue(false, forKey: "drawsBackground")
        underPageBackgroundColor = .clear
        #endif
    }
}
