//
//  YueduMacApp.swift
//  Yuedu Mac
//
//  Entry point of the native macOS app. Shared code joins this target from `Modules/`
//  through the file lists in `xcconfig/YueduMac.xcconfig`, folder by folder or file by
//  file. Plan: Technotes/MacAppPlan-2026-12-14.md.
//

import AppKit
import CloudKit
import SwiftUI

@main
struct YueduMacApp: App {
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var appDelegate

    /// The library window, and one window per open book (Technotes/MacLayout-2026-12-16.md §4.1).
    var body: some Scene {
        Window(localized("書架"), id: MacWindowID.library) {
            MacLibraryWindow()
                .environmentObject(appDelegate.library)
                .environment(appDelegate.bookImport)
        }
        .commands {
            MacUpdateCommands(updater: appDelegate.updater)
            MacLibraryCommands(bookImport: appDelegate.bookImport)
            MacReaderCommands(appearance: appDelegate.readerAppearance)
        }

        // Keyed by the book: opening a book that has a window brings that window forward.
        // No 新增視窗: a book window always reads a book.
        WindowGroup(id: MacWindowID.book, for: MacBookWindowTarget.self) { $target in
            MacBookWindow(target: target)
                .environmentObject(appDelegate.library)
                .environment(appDelegate.readerAppearance)
                .environment(appDelegate.pro)
        }
        // Wide enough for two pages side by side; a window the reader resized keeps its size.
        .defaultSize(width: 1100, height: 760)
        .commandsRemoved()
    }
}

/// Owns the app's one library, so quitting can wait for it to be written, its 匯入書籍…, how every
/// open book is drawn, whether the reader has Pro and the app's updates.
@MainActor
final class MacAppDelegate: NSObject, NSApplicationDelegate {
    let library = BookStore()
    let bookImport = MacBookImport()
    let readerAppearance = MacReaderAppearance()
    let pro = MacProStatus()
    let updater = MacUpdater()

    func applicationDidFinishLaunching(_ notification: Notification) {
        readerAppearance.followDevice()
        updater.start()
        NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: .main) { [pro] _ in
            Task { await pro.check() }
        }
    }

    /// Pro may have been bought, renewed or ended on the reader's iPhone since. Launching the app
    /// ends here too.
    func applicationDidBecomeActive(_ notification: Notification) {
        Task { await pro.check() }
    }

    /// Quits once the open books are closed and the shelf's pending save is on disk: the shelf
    /// debounces its writes, and a quit that did not wait would drop the last ones. Readers write
    /// their places to their position files as they turn; a place a file refused (a full disk) is
    /// tried a last time here, and one still refused is lost (`ReadingPlaceWriter`).
    ///
    /// Waits on the main thread, the app's last work. Not `.terminateLater` with a task: AppKit
    /// runs the main run loop in its modal panel mode until the reply, and the main actor's
    /// queue is not served there, so the task never started and the app never quit.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MacReaderSession.closeOpenBooks()
        for (book, written) in ReadingPlaceWriter.Ledger.shared.writeKeptPlaces() {
            guard let id = UUID(uuidString: book) else { continue }
            library.updatePosition(bookId: id, position: written.progress)
        }
        // One write for every book's new percentage, however many windows were open.
        library.saveMetaImmediately()
        library.waitForQueuedWrites()
        return .terminateNow
    }
}
