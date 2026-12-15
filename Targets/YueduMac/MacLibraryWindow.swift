//
//  MacLibraryWindow.swift
//  Yuedu Mac
//
//  The app's one library window: the bookshelf. A book opens in its own window
//  (`MacBookWindow`). 匯入書籍… (the shelf's button, or the menu bar's ⌘O from any window) copies
//  EPUB files into the library with the iOS import (`BookStore.importEpub`).
//  Technotes/MacLayout-2026-12-16.md §4.1, Technotes/MacAppPlan-2026-12-14.md.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The app's 匯入書籍…: the menu bar's command opens the library window and its file picker.
@MainActor
@Observable
final class MacBookImport {
    /// The file picker is up.
    var picksBooks = false
    /// Picked books are being copied into the library.
    var importing = false

    func pickBooks() {
        guard !importing else { return }
        picksBooks = true
    }
}

struct MacLibraryWindow: View {
    @EnvironmentObject private var library: BookStore
    @Environment(MacBookImport.self) private var bookImport
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var importFailures: [String] = []

    var body: some View {
        @Bindable var bookImport = bookImport
        MacShelfView(importing: bookImport.importing, onImport: bookImport.pickBooks, onOpen: open, onDelete: delete)
            .frame(minWidth: 640, minHeight: 480)
            .fileImporter(isPresented: $bookImport.picksBooks, allowedContentTypes: [.epub], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls):
                    Task { await importBooks(urls) }
                case .failure(let error):
                    AppLogger.error("Mac book picker failed", error: error)
                    importFailures = [error.localizedDescription]
                }
            }
            .alert(
                localized("匯入失敗："),
                isPresented: Binding(get: { !importFailures.isEmpty }, set: { if !$0 { importFailures = [] } })
            ) {
                Button(localized("好")) {}
            } message: {
                Text(importFailures.joined(separator: "\n"))
            }
            #if DEBUG
            .task { openBookFromLaunchArguments() }
            #endif
    }

    /// Opens the book's window, or brings it forward if the book is already open.
    private func open(_ book: ReadingBook) {
        openWindow(id: MacWindowID.book, value: MacBookWindowTarget.shelfBook(book.id))
    }

    /// Closes the book's window first, so its reader stops and saves its place before the book's
    /// file and record go.
    private func delete(_ book: ReadingBook) {
        MacReaderSession.closeBook(book.id.uuidString)
        dismissWindow(id: MacWindowID.book, value: MacBookWindowTarget.shelfBook(book.id))
        library.delete(bookId: book.id)
    }

    /// Copies each picked file into the library, one at a time; the files that could not be read
    /// are named together afterwards.
    private func importBooks(_ urls: [URL]) async {
        bookImport.importing = true
        defer { bookImport.importing = false }
        var failures: [String] = []
        for url in urls {
            let name = url.lastPathComponent
            // The picker grants the files it returns; one it cannot open is named, not skipped.
            guard url.startAccessingSecurityScopedResource() else {
                AppLogger.error("Picked book is not readable", context: ["file": name])
                failures.append(name)
                continue
            }
            defer { url.stopAccessingSecurityScopedResource() }
            do {
                // A file that is not a readable EPUB is refused here, not shelved as a book that
                // cannot open.
                try await library.importEpub(url: url, requireValidPublication: true)
            } catch {
                AppLogger.error("Mac book import failed", error: error, context: ["file": name])
                failures.append("\(name)：\(error.localizedDescription)")
            }
        }
        importFailures = failures
    }

    #if DEBUG
    /// Launch arguments that check the library and the reader without the picker (paths inside
    /// the app's container):
    /// - `-mac-import-book <path>` imports the file, then opens the shelf's newest book;
    /// - `-mac-open-shelf-book YES` opens the shelf's most recently read book where it was left;
    ///   with `-mac-open-shelf-book-again YES` it asks for that book's window a second time;
    /// - `-mac-open-book <path>` opens a file outside the library (no saved place);
    /// - `-mac-quit-after <seconds>` quits as the menu's Quit does, so the shelf is written first;
    ///   with `-mac-snapshot-window <path>` the library window is drawn into a PNG at `<path>`
    ///   just before.
    /// Add `-ApplePersistenceIgnoreState YES` so the windows of an earlier run are not restored.
    private func openBookFromLaunchArguments() {
        let defaults = UserDefaults.standard
        if defaults.double(forKey: "mac-quit-after") > 0 {
            Timer.scheduledTimer(withTimeInterval: defaults.double(forKey: "mac-quit-after"), repeats: false) { _ in
                Task { @MainActor in
                    if let path = UserDefaults.standard.string(forKey: "mac-snapshot-window") {
                        Self.snapshotLibraryWindow(to: URL(fileURLWithPath: path))
                    }
                    NSApp.terminate(nil)
                }
            }
        }
        if let path = defaults.string(forKey: "mac-import-book") {
            Task {
                do {
                    let book = try await library.importEpub(url: URL(fileURLWithPath: path), requireValidPublication: true)
                    open(book)
                } catch {
                    AppLogger.error("Mac check import failed", error: error)
                }
            }
        } else if defaults.bool(forKey: "mac-open-shelf-book"),
                  let book = library.records.filter(\.isInBookshelf)
                    .max(by: { ($0.lastOpenedDate ?? $0.addedDate) < ($1.lastOpenedDate ?? $1.addedDate) }) {
            open(book)
            if defaults.bool(forKey: "mac-open-shelf-book-again") { open(book) }
        } else if let path = defaults.string(forKey: "mac-open-book") {
            openWindow(id: MacWindowID.book, value: MacBookWindowTarget.file(path: path))
        }
    }

    /// Draws the library window's content into a PNG.
    private static func snapshotLibraryWindow(to url: URL) {
        guard let view = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix(MacWindowID.library) == true })?.contentView
                ?? NSApp.windows.first(where: \.isVisible)?.contentView,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        do {
            try bitmap.representation(using: .png, properties: [:])?.write(to: url)
        } catch {
            AppLogger.error("Window snapshot could not be written", error: error)
        }
    }
    #endif
}

/// The menu bar's library commands, for every window: 匯入書籍… opens the library window and its
/// file picker.
struct MacLibraryCommands: Commands {
    let bookImport: MacBookImport
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button(localized("Mac.ImportBooks")) {
                openWindow(id: MacWindowID.library)
                bookImport.pickBooks()
            }
            .keyboardShortcut("o")
            .disabled(bookImport.importing)
        }
    }
}

#Preview {
    MacLibraryWindow()
        .environmentObject(BookStore(metadataFileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("mac-library-preview.json")))
        .environment(MacBookImport())
}
