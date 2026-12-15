//
//  MacRootView.swift
//  Yuedu Mac
//
//  A window: the bookshelf, or the book opened from it. 匯入書籍… (the window's button, or the
//  menu bar's ⌘O) copies EPUB files into the library with the iOS import
//  (`BookStore.importEpub`), whether a book is open or not. Technotes/MacAppPlan-2026-12-14.md.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A window's 匯入書籍…, which the menu bar's command reaches through the focused window.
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

struct MacRootView: View {
    @EnvironmentObject private var library: BookStore
    @State private var reader: MacReaderSession?
    @State private var bookImport = MacBookImport()
    @State private var importFailures: [String] = []

    var body: some View {
        Group {
            if let reader {
                MacReaderView(reader: reader, onClose: closeBook)
            } else {
                MacShelfView(importing: bookImport.importing, onImport: bookImport.pickBooks, onOpen: open)
            }
        }
        .frame(minWidth: 640, minHeight: 480)
        .focusedSceneValue(\.macBookImport, bookImport)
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
        .onDisappear { reader?.close() }
        #if DEBUG
        .task { openBookFromLaunchArguments() }
        #endif
    }

    private func open(_ book: ReadingBook) {
        let positions = JSONFileReadingPositionStore()
        let key = book.id.uuidString
        var start = CoreTextReadingPosition.chapterStart(0)
        var record: MacReadingRecord? = MacReadingRecord(
            library: library, bookID: book.id, places: ReadingPlaceWriter(store: positions, bookID: key)
        )
        do {
            if let saved = try positions.loadChecked(for: key) { start = saved }
        } catch {
            // The saved place is there and cannot be read: the book opens at its start, and this
            // reading saves nothing over the file (it may be readable again, or by a newer build).
            AppLogger.error("Saved reading place could not be read; this reading does not replace it",
                            error: error, context: ["book": key])
            record = nil
        }
        library.updateLastOpened(bookId: book.id)
        reader = MacReaderSession(fileURL: library.localEPUBURL(for: book), bookID: key, from: start, record: record)
    }

    private func closeBook() {
        reader?.close()
        reader = nil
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
    /// - `-mac-open-book <path>` opens a file outside the library (no saved place);
    /// - `-mac-quit-after <seconds>` quits as the menu's Quit does, so the shelf is written first;
    ///   with `-mac-snapshot-window <path>` the window is drawn into a PNG at `<path>` just before.
    private func openBookFromLaunchArguments() {
        let defaults = UserDefaults.standard
        if defaults.double(forKey: "mac-quit-after") > 0 {
            Timer.scheduledTimer(withTimeInterval: defaults.double(forKey: "mac-quit-after"), repeats: false) { _ in
                Task { @MainActor in
                    if let path = UserDefaults.standard.string(forKey: "mac-snapshot-window") {
                        Self.snapshotWindow(to: URL(fileURLWithPath: path))
                    }
                    NSApp.terminate(nil)
                }
            }
        }
        guard reader == nil else { return }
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
        } else if let path = defaults.string(forKey: "mac-open-book") {
            reader = MacReaderSession(fileURL: URL(fileURLWithPath: path), bookID: (path as NSString).lastPathComponent)
        }
    }

    /// Draws the key (or first visible) window's content into a PNG.
    private static func snapshotWindow(to url: URL) {
        guard let view = (NSApp.keyWindow ?? NSApp.windows.first(where: \.isVisible))?.contentView,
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

extension FocusedValues {
    /// The focused window's 匯入書籍….
    @Entry var macBookImport: MacBookImport?
}

/// The menu bar's commands for the focused window.
struct MacLibraryCommands: Commands {
    @FocusedValue(\.macBookImport) private var bookImport

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button(localized("Mac.ImportBooks")) { bookImport?.pickBooks() }
                .keyboardShortcut("o")
                .disabled(bookImport == nil || bookImport?.importing == true)
        }
    }
}

#Preview {
    MacRootView()
        .environmentObject(BookStore(metadataFileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("mac-root-preview.json")))
}
