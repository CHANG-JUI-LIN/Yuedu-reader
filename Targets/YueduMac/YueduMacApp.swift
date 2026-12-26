//
//  YueduMacApp.swift
//  Yuedu Mac
//
//  Entry point of the native macOS app. The code shared with the iOS app is everything in
//  `Modules/` and `Targets/Yuedu/` but the files `xcconfig/YueduMac.xcconfig` leaves out; what
//  stands in for those is in `Counterparts/`. Plan: Technotes/MacAppPlan-2026-12-14.md.
//

import AppKit
import CloudKit
import SwiftUI
#if canImport(GoogleSignIn)
import GoogleSignIn
#endif

@main
struct YueduMacApp: App {
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var appDelegate

    /// The main window, one window per open book, 設定 and the audiobook player
    /// (Technotes/MacLayout-2026-12-16.md §4.1).
    var body: some Scene {
        Window(localized("閱讀"), id: MacWindowID.main) {
            MacMainWindow()
                .macAppRoot(library: appDelegate.library)
                .environment(appDelegate.model)
        }
        .defaultSize(width: 1180, height: 780)
        .commands {
            MacUpdateCommands(updater: appDelegate.updater)
            MacMainCommands(model: appDelegate.model)
            MacReaderCommands()
        }

        // Keyed by the book: opening a book that has a window brings that window forward.
        // No 新增視窗: a book window always reads a book.
        WindowGroup(id: MacWindowID.book, for: MacBookWindowTarget.self) { $target in
            MacBookWindow(target: target)
                .macAppRoot(library: appDelegate.library)
                .environment(appDelegate.readerAppearance)
                .environment(SubscriptionStore.shared.status)
        }
        // Wide enough for two pages side by side; a window the reader resized keeps its size.
        .defaultSize(width: 1100, height: 760)
        .commandsRemoved()
        // A file or a link opened from outside is the app delegate's, not a new window's.
        .handlesExternalEvents(matching: [])

        Window(localized("設定"), id: MacWindowID.settings) {
            MacSettingsWindow(updater: appDelegate.updater)
                .macAppRoot(library: appDelegate.library)
                .environment(appDelegate.model)
        }
        .defaultSize(width: 880, height: 640)
        .commandsRemoved()
        .handlesExternalEvents(matching: [])

        Window(localized("有聲書"), id: MacWindowID.player) {
            MacPlayerWindow()
                .macAppRoot(library: appDelegate.library)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(DSLayout.macPlayerWindowSize)
        .commandsRemoved()
        .handlesExternalEvents(matching: [])
    }
}

/// Owns the app's one library, so quitting can wait for it to be written, what the main window
/// shows, how every open book is drawn and the app's updates.
@MainActor
final class MacAppDelegate: NSObject, NSApplicationDelegate {
    let library: BookStore
    let model: MacMainModel
    let readerAppearance: MacReaderAppearance
    let updater = MacUpdater()
    private let launch: MacAppLaunch

    override init() {
        // Before the first store: they read what the migrations leave behind.
        MacAppLaunch.prepare()
        library = BookStore(legacyReaderSettingsDefaults: .standard, offShelfReadRecordsDefaults: .standard,
                            readingGenres: ReadingGenreRecorder.shared)
        model = MacMainModel()
        readerAppearance = MacReaderAppearance()
        launch = MacAppLaunch(library: library)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        readerAppearance.followDevice()
        updater.start()
        launch.start()
        NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: .main) { _ in
            Task { await SubscriptionStore.shared.refreshAllEntitlements() }
        }
        // An open sheet (新手導覽) otherwise keeps the app from quitting, and the Mac from shutting down.
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { notification in
            let window = notification.object as? NSWindow
            MainActor.assumeIsolated {
                if window?.isSheet == true { window?.preventsApplicationTerminationWhenModal = false }
            }
        }
    }

    /// Pro may have been bought, renewed or ended on the reader's iPhone since, among the rest that
    /// is looked at again. Launching the app ends here too.
    func applicationDidBecomeActive(_ notification: Notification) { launch.becameActive() }

    func applicationDidResignActive(_ notification: Notification) { launch.resignedActive() }

    /// A file opened from Finder, a sign-in coming back from the browser, or an import link.
    func application(_ application: NSApplication, open urls: [URL]) {
        MacWindows.shared.open(MacWindowID.main)
        for url in urls {
            if url.isFileURL {
                let importer = SharedImportQueueDrainer.shared
                importer.bind(bookStore: library)
                Task { await importer.openFile(url) }
                continue
            }
            #if canImport(GoogleSignIn)
            if GIDSignIn.sharedInstance.handle(url) { continue }
            #endif
            model.open(url)
        }
    }

    /// The main window comes back when the Dock's icon is clicked with every window closed.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool { true }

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
        BookSourceStore.shared.flushPendingWrites()
        // One write for every book's new percentage, however many windows were open.
        library.saveMetaImmediately()
        library.waitForQueuedWrites()
        return .terminateNow
    }
}
