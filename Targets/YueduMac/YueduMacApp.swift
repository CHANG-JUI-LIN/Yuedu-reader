//
//  YueduMacApp.swift
//  Yuedu Mac
//
//  Entry point of the native macOS app. Shared code joins this target from `Modules/`
//  through the file lists in `xcconfig/YueduMac.xcconfig`, folder by folder or file by
//  file. Plan: Technotes/MacAppPlan-2026-12-14.md.
//

import AppKit
import SwiftUI

@main
struct YueduMacApp: App {
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            MacRootView()
                .environmentObject(appDelegate.library)
        }
        .commands {
            MacLibraryCommands()
            MacReaderCommands()
        }
    }
}

/// Owns the app's one library, so quitting can wait for it to be written.
@MainActor
final class MacAppDelegate: NSObject, NSApplicationDelegate {
    let library = BookStore()

    /// Quits once the open books are closed and the shelf's pending save is on disk: the shelf
    /// debounces its writes, and a quit that did not wait would drop the last ones. Readers write
    /// their places to their position files as they turn.
    ///
    /// Waits on the main thread, the app's last work. Not `.terminateLater` with a task: AppKit
    /// runs the main run loop in its modal panel mode until the reply, and the main actor's
    /// queue is not served there, so the task never started and the app never quit.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MacReaderSession.closeOpenBooks()
        // One write for every book's new percentage, however many windows were open.
        library.saveMetaImmediately()
        library.waitForQueuedWrites()
        return .terminateNow
    }
}
