//
//  YueduMacApp.swift
//  Yuedu Mac
//
//  Entry point of the native macOS app. Shared code joins this target from `Modules/`
//  folder by folder: the `Modules` membership exceptions of the `Yuedu Mac` target in
//  `Yuedu-Reader.xcodeproj` list what is not ported yet, so porting a folder means
//  deleting its line there. Plan: Technotes/MacAppPlan-2026-12-14.md.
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
