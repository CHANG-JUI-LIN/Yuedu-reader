//
//  MacLibraryWindow.swift
//  Yuedu Mac
//
//  The app's one library window: the sidebar (`MacShelfSidebar`) and the bookshelf of its row
//  (`MacShelfView`). A book opens in its own window
//  (`MacBookWindow`). 匯入書籍… (the shelf's button, or the menu bar's ⌘O from any window) copies
//  EPUB files into the library with the iOS import (`BookStore.importEpub`); so do EPUB files
//  dragged in from Finder.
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
    @State private var scope = BookshelfScope.everything
    /// Files are being dragged over the shelf.
    @State private var dropTargeted = false

    var body: some View {
        @Bindable var bookImport = bookImport
        let listed = scope.stillListed(in: library.books)
        NavigationSplitView {
            MacShelfSidebar(selection: $scope)
        } detail: {
            MacShelfView(scope: listed, importing: bookImport.importing, onImport: bookImport.pickBooks,
                         onOpen: open, onDelete: delete)
                .dropDestination(for: URL.self) { urls, _ in
                    guard !bookImport.importing, !urls.isEmpty else { return false }
                    Task { await importBooks(urls) }
                    return true
                } isTargeted: { dropTargeted = $0 }
                .overlay {
                    if dropTargeted {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(Color.accentColor, lineWidth: 3)
                            .padding(4)
                            .allowsHitTesting(false)
                    }
                }
        }
        .frame(minWidth: 760, minHeight: 480)
        // The row's last book went: the sidebar no longer lists it.
        .onChange(of: listed != scope, initial: true) { _, unlisted in
            if unlisted { scope = listed }
        }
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

    /// Closes each book's window first, so its reader stops and saves its place before the
    /// book's file and record go.
    private func delete(_ books: [ReadingBook]) {
        for book in books {
            MacReaderSession.closeBook(book.id.uuidString)
            dismissWindow(id: MacWindowID.book, value: MacBookWindowTarget.shelfBook(book.id))
        }
        library.delete(bookIds: books.map(\.id))
    }

    /// Copies each picked or dropped file into the library, one at a time; the files that could not
    /// be read are named together afterwards. Returns the books it shelved.
    @discardableResult
    private func importBooks(_ urls: [URL]) async -> [ReadingBook] {
        bookImport.importing = true
        defer { bookImport.importing = false }
        var failures: [String] = []
        var imported: [ReadingBook] = []
        // A new book is in no group: a shelf showing a group, or another kind, would not show it.
        defer { if imported.contains(where: { !scope.includes($0) }) { scope = .everything } }
        for url in urls {
            let name = url.lastPathComponent
            // The picker only offers EPUB files; a drop can bring anything, a folder included.
            guard UTType(filenameExtension: url.pathExtension)?.conforms(to: .epub) == true else {
                failures.append("\(name)：\(localized("此格式暫不支援匯入"))")
                continue
            }
            // The picker's files come with access to start; a drop's come readable with the drag.
            // A file neither lets the app read fails to import below, and is named.
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                // A folder named like an EPUB would be copied whole before it is found not to be one.
                guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                    failures.append("\(name)：\(localized("此格式暫不支援匯入"))")
                    continue
                }
                // A file that is not a readable EPUB is refused here, not shelved as a book that
                // cannot open.
                imported.append(try await library.importEpub(url: url, requireValidPublication: true))
            } catch {
                AppLogger.error("Mac book import failed", error: error, context: ["file": name])
                failures.append("\(name)：\(error.localizedDescription)")
            }
        }
        importFailures = failures
        return imported
    }

    #if DEBUG
    /// Launch arguments that check the library and the reader without the picker (paths inside
    /// the app's container):
    /// - `-mac-shelf-scope <kind>` selects a 書籍類型 in the sidebar (`BookshelfCategory`'s raw
    ///   value: all, online, local, comic, audio, video), `-mac-shelf-scope group:<name>` a 分組;
    /// - `-mac-import-book <path>` imports the file as a picked or dropped one is, then opens it;
    /// - `-mac-open-shelf-book YES` opens the shelf's most recently read book where it was left;
    ///   with `-mac-open-shelf-book-again YES` it asks for that book's window a second time;
    /// - `-mac-open-book <path>` opens a file outside the library (no saved place);
    /// - `-mac-quit-after <seconds>` quits as the menu's Quit does, so the shelf is written first;
    ///   with `-mac-snapshot-window <path>` the library window is drawn into a PNG at `<path>`
    ///   just before, and its sidebar rows, its toolbar (which the PNG leaves out) and the menu
    ///   bar's menus are logged as `[MacCheck]` lines.
    /// Add `-ApplePersistenceIgnoreState YES` so the windows of an earlier run are not restored.
    private func openBookFromLaunchArguments() {
        let defaults = UserDefaults.standard
        if let value = defaults.string(forKey: "mac-shelf-scope") {
            if value.hasPrefix("group:") {
                scope = .group(String(value.dropFirst("group:".count)))
            } else if let category = BookshelfCategory(rawValue: value) {
                scope = .category(category)
            }
        }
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
                let books = await importBooks([URL(fileURLWithPath: path)])
                AppLogger.info("[MacCheck] imported \(books.map(\.title)) failures=\(importFailures)")
                books.first.map(open)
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

    /// Draws the library window's content into a PNG, and logs its sidebar, toolbar and the menu bar.
    private static func snapshotLibraryWindow(to url: URL) {
        guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix(MacWindowID.library) == true })
                ?? NSApp.windows.first(where: \.isVisible),
              let view = window.contentView,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        do {
            try bitmap.representation(using: .png, properties: [:])?.write(to: url)
        } catch {
            AppLogger.error("Window snapshot could not be written", error: error)
        }
        AppLogger.info("[MacCheck] window title=\(window.title)")
        // The sidebar draws its rows in layers neither snapshot shows: its rows and the selected one.
        if let outline = Self.firstSubview(of: NSOutlineView.self, in: view) {
            AppLogger.info("[MacCheck] sidebar rows=\(outline.numberOfRows) selected=\(Array(outline.selectedRowIndexes))")
        }
        if let toolbar = window.toolbar {
            AppLogger.info("[MacCheck] toolbar " + toolbar.items.map(\.label).filter { !$0.isEmpty }.joined(separator: ", "))
        }
        for item in NSApp.mainMenu?.items ?? [] {
            item.submenu?.update()
            let entries = (item.submenu?.items ?? []).filter { !$0.isSeparatorItem && !$0.isHidden }.map { entry in
                let sub = entry.submenu.map { " ▸ [" + $0.items.map { ($0.state == .on ? "✓" : "") + $0.title }.joined(separator: ", ") + "]" } ?? ""
                return "\(entry.title)\(entry.isEnabled ? "" : " (off)")\(entry.keyEquivalent.isEmpty ? "" : " key=\(entry.keyEquivalent)")\(sub)"
            }
            AppLogger.info("[MacCheck] menu \(item.title): \(entries.joined(separator: " | "))")
        }
    }

    private static func firstSubview<View: NSView>(of type: View.Type, in view: NSView) -> View? {
        if let match = view as? View { return match }
        return view.subviews.lazy.compactMap { firstSubview(of: type, in: $0) }.first
    }
    #endif
}

/// The menu bar's library commands, for every window: 匯入書籍… opens the library window and its
/// file picker; 新增分組… puts the shelf's selection in a new group. 顯示方式 sorts the shelf while the library window is in front, and shows or hides
/// its sidebar.
struct MacLibraryCommands: Commands {
    let bookImport: MacBookImport
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.macShelfOrder) private var shelfOrder
    @FocusedValue(\.macShelfNewGroup) private var newGroup

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button(localized("Mac.ImportBooks")) {
                openWindow(id: MacWindowID.library)
                bookImport.pickBooks()
            }
            .keyboardShortcut("o")
            .disabled(bookImport.importing)
            // For the shelf's selection, as Apple Books' 新增選集 is.
            Button(localized("Mac.NewGroup")) { newGroup?() }
                .keyboardShortcut("n")
                .disabled(newGroup == nil)
        }
        // Only while the shelf is in front, as Apple Books' 顯示方式 shows what the front window has.
        CommandGroup(before: .sidebar) {
            if let shelfOrder {
                MacShelfSortPicker(selection: shelfOrder)
            }
        }
        SidebarCommands()
    }
}

#Preview {
    MacLibraryWindow()
        .environmentObject(BookStore(metadataFileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("mac-library-preview.json")))
        .environment(MacBookImport())
}
