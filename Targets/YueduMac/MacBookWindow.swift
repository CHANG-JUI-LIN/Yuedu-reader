//
//  MacBookWindow.swift
//  Yuedu Mac
//
//  A book's own window. The window group is keyed by the book (`MacBookWindowTarget`), and
//  opening a book that already has a window brings that window forward instead of opening a
//  second one: a book is read in one window at a time, so no two readers save places for it.
//  Technotes/MacLayout-2026-12-16.md §4.1.
//

import SwiftUI

/// The scene identifiers of the app's windows.
enum MacWindowID {
    /// The app's main window (`MacMainWindow`).
    static let main = "main"
    /// A book's window (`MacBookWindow`), one per book.
    static let book = "book"
    /// 設定 (`MacSettingsWindow`).
    static let settings = "settings"
    /// The audiobook player (`MacPlayerWindow`).
    static let player = "player"
}

/// What a book window reads: the value its window group is keyed by.
enum MacBookWindowTarget: Codable, Hashable {
    /// A book on the shelf, by its record.
    case shelfBook(UUID)
    #if DEBUG
    /// A file outside the library, for the `-mac-open-book` launch argument: no saved place.
    case file(path: String)
    #endif
}

struct MacBookWindow: View {
    @EnvironmentObject private var library: BookStore
    @Environment(MacReaderAppearance.self) private var appearance
    @Environment(MacProStatus.self) private var pro
    /// Nil only for a window the system restored without its value.
    let target: MacBookWindowTarget?

    @State private var reader: MacReaderSession?
    @State private var missing = false

    var body: some View {
        Group {
            if let reader {
                MacReaderView(reader: reader)
            } else if missing {
                ContentUnavailableView(localized("無法開啟書籍"), systemImage: "book.closed")
            } else {
                // Something to appear before the reader exists: an empty group never appears,
                // so the window would never open its book.
                Color.clear
            }
        }
        .frame(minWidth: 480, minHeight: 480)
        .onAppear(perform: openIfNeeded)
        .onDisappear { reader?.close() }
    }

    private func openIfNeeded() {
        guard reader == nil, !missing else { return }
        switch target {
        case .shelfBook(let id):
            // A window restored at launch for a book deleted since has nothing to read.
            guard let book = library.shelfRecord(id: id) else {
                AppLogger.error("Book window has no shelf book", context: ["book": id.uuidString])
                missing = true
                return
            }
            reader = Self.reader(for: book, in: library, style: appearance.style, pro: pro)
        #if DEBUG
        case .file(let path):
            reader = MacReaderSession(fileURL: URL(fileURLWithPath: path), bookID: (path as NSString).lastPathComponent,
                                      style: appearance.style, pro: pro)
        #endif
        case nil:
            missing = true
        }
    }

    /// A reader for a shelf book, from the place it was left: a place its position file refused
    /// earlier in this run, else the file's. A saved place that cannot be read opens the book at
    /// its start and is not replaced by this reading.
    private static func reader(for book: ReadingBook, in library: BookStore, style: MacReaderStyle,
                               pro: MacProStatus) -> MacReaderSession {
        let positions = JSONFileReadingPositionStore()
        let key = book.id.uuidString
        var start = CoreTextReadingPosition.chapterStart(0)
        let places = ReadingPlaceWriter(store: positions, bookID: key)
        var record = MacReadingRecord(library: library, bookID: book.id, places: places)
        do {
            if let saved = try positions.loadChecked(for: key) { start = saved }
        } catch {
            // The saved place is there and cannot be read: the book opens at its start, and this
            // reading saves nothing over the file (it may be readable again, or by a newer build).
            AppLogger.error("Saved reading place could not be read; this reading does not replace it",
                            error: error, context: ["book": key])
            record.savesPlaces = false
        }
        // Read past the file's place before the disk filled: still kept, to be written.
        if let kept = places.keptPlace { start = kept }
        library.updateLastOpened(bookId: book.id)
        AppLogger.info("[MacReader] book window opened", context: ["book": key])
        return MacReaderSession(fileURL: library.localEPUBURL(for: book), bookID: key, style: style, pro: pro, from: start,
                                record: record)
    }
}

#Preview {
    MacBookWindow(target: nil)
        .environmentObject(BookStore(metadataFileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("mac-book-window-preview.json")))
        .environment(MacReaderAppearance())
        .environment(MacProStatus())
}
