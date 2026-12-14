//
//  YueduMacApp.swift
//  Yuedu Mac
//
//  Entry point of the native macOS app. Shared code joins this target from `Modules/`
//  through the file lists in `xcconfig/YueduMac.xcconfig`, folder by folder or file by
//  file. Plan: Technotes/MacAppPlan-2026-12-14.md.
//

import SwiftUI

@main
struct YueduMacApp: App {
    var body: some Scene {
        WindowGroup {
            MacRootView()
        }
    }
}
