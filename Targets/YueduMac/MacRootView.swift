//
//  MacRootView.swift
//  Yuedu Mac
//
//  Placeholder content of the main window until the bookshelf is ported
//  (Technotes/MacAppPlan-2026-12-14.md, phase 1).
//

import AppKit
import SwiftUI

struct MacRootView: View {
    var body: some View {
        let appIcon: PlatformImage = NSApplication.shared.applicationIconImage
        Image(nsImage: appIcon)
            .resizable()
            .frame(width: 128, height: 128)
            .accessibilityHidden(true)
            .frame(minWidth: 640, minHeight: 480)
    }
}

#Preview {
    MacRootView()
}
