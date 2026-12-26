#if DEBUG
import AppKit
import SwiftUI

/// Launch arguments that open pages and books without a hand on the mouse, and write down what is
/// on screen (`scripts/mac_check.sh`). Paths are inside the app's container:
/// - `-mac-page <page>` opens a row of the sidebar: explore, subscriptions, sources, modules,
///   remote, `shelf:<kind>` (`BookshelfCategory`'s raw value: all, online, local, comic, audio,
///   video) or `group:<name>`;
/// - `-mac-search <words>` searches from the sidebar's field;
/// - `-mac-settings <page>` opens 設定 at a page (`MacSettingsPage`'s raw value);
/// - `-mac-import-book <path>` imports the file as a picked or dropped one is, then opens it;
/// - `-mac-open-shelf-book YES` opens the shelf's most recently read book where it was left; with
///   `-mac-open-shelf-book-again YES` it asks for that book's window a second time;
/// - `-mac-open-book <path>` opens a file outside the library (no saved place);
/// - `-mac-quit-after <seconds>` quits as the menu's Quit does, so the shelf is written first; with
///   `-mac-snapshot-window <path>` the main window is drawn into a PNG at `<path>` just before, and
///   its sidebar rows, its toolbar (which the PNG leaves out) and the menu bar's menus are logged
///   as `[MacCheck]` lines.
/// Add `-ApplePersistenceIgnoreState YES` so the windows of an earlier run are not restored.
@MainActor
enum MacMainWindowChecks {
    private static var hasRun = false

    static func run(library: BookStore, model: MacMainModel, openWindow: OpenWindowAction) {
        guard !hasRun else { return }
        hasRun = true
        let defaults = UserDefaults.standard
        if let page = defaults.string(forKey: "mac-page") { open(page, in: model) }
        if let words = defaults.string(forKey: "mac-search") {
            model.showsSearch = true
            model.search.text = words
            model.search.submit()
        }
        if let page = defaults.string(forKey: "mac-settings").flatMap(MacSettingsPage.init(rawValue:)) {
            model.settingsPage = page
            openWindow(id: MacWindowID.settings)
        }
        let quitAfter = defaults.double(forKey: "mac-quit-after")
        if quitAfter > 0 {
            Timer.scheduledTimer(withTimeInterval: quitAfter, repeats: false) { _ in
                Task { @MainActor in
                    if let path = UserDefaults.standard.string(forKey: "mac-snapshot-window") {
                        snapshotMainWindow(to: URL(fileURLWithPath: path))
                    }
                    NSApp.terminate(nil)
                }
            }
        }
        let open = { (book: ReadingBook) in
            openWindow(id: MacWindowID.book, value: MacBookWindowTarget.shelfBook(book.id))
        }
        if let path = defaults.string(forKey: "mac-import-book") {
            Task {
                let books = await model.importer.importFiles([URL(fileURLWithPath: path)], into: library)
                AppLogger.info("[MacCheck] imported \(books.map(\.title)) failures=\(model.importer.failures)")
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

    private static func open(_ page: String, in model: MacMainModel) {
        let parts = page.split(separator: ":", maxSplits: 1).map(String.init)
        switch parts.first {
        case "explore": model.select(.explore)
        case "subscriptions": model.select(.subscriptions)
        case "sources": model.select(.library(.sources))
        case "modules": model.select(.library(.modules))
        case "remote": model.select(.library(.remoteLibraries))
        case "shelf": model.select(.shelf(.category(parts.last.flatMap(BookshelfCategory.init(rawValue:)) ?? .all)))
        case "group": model.select(.shelf(.group(parts.last ?? "")))
        default: AppLogger.error("[MacCheck] -mac-page names no page: \(page)")
        }
    }

    /// Draws the main window's content into a PNG, and logs its sidebar, toolbar and the menu bar.
    private static func snapshotMainWindow(to url: URL) {
        guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix(MacWindowID.main) == true })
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
        if let outline = firstSubview(of: NSOutlineView.self, in: view) {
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
}
#endif
