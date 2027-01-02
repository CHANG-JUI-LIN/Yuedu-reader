#if DEBUG
import AppKit
import SwiftUI
import WebKit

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
/// - `-mac-check-pages "<step>,<step>…"` runs the steps one after another, each a moment after the one
///   before: a page as `-mac-page` names it, `search:<words>`, `settings:<page>`, `import:<folder>`
///   (its files, as picked ones), `rss` (a feed of two articles, the first one opened), `dark:YES|NO`,
///   `source:<file>` (來源配置 to import), `online:<title>` (shelves that book from its source and opens
///   it; `shelve:<title>` leaves it closed; `synced:<title>` shelves it as the sync brings one from another device), `window:<width>x<height>`, `front:<window>` (`main`, `settings`, `book`), `wait:<seconds>`, `shot:<name>`
///   (`scripts/mac_check.sh` takes a picture of the screen), `press:<name>` (it clicks what has that
///   name; `double:<name>` twice), `text:<letters>` (it types them), `labels:<name>` (it writes down what VoiceOver reads in
///   the front window), `web:<name>` (a picture of the front window's web page) and `quit`.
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
        let steps = (defaults.string(forKey: "mac-check-pages") ?? "").split(separator: ",").map(String.init)
        if !steps.isEmpty { Task { await tour(steps, library: library, model: model, openWindow: openWindow) } }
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

    private static func tour(_ steps: [String], library: BookStore, model: MacMainModel, openWindow: OpenWindowAction) async {
        for step in steps {
            let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
            let value = parts.count > 1 ? parts[1] : ""
            AppLogger.info("[MacCheck] step \(step)")
            // Written to a file, the log would otherwise wait for its buffer to fill.
            fflush(nil)
            var pause = 1.5
            switch parts[0] {
            case "search":
                model.showsSearch = true
                model.search.text = value
                // The page is up while a person types; a submission before it is one it never sees.
                // convention-allow: timing-wait a Debug tour's pace, for a person to see each page
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                model.search.submit()
                pause = 8
            case "settings":
                model.settingsPage = MacSettingsPage(rawValue: value) ?? .general
                openWindow(id: MacWindowID.settings)
            case "import":
                do {
                    let files = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: value), includingPropertiesForKeys: nil)
                    let books = await model.importer.importFiles(files.sorted { $0.path < $1.path }, into: library)
                    AppLogger.info("[MacCheck] imported \(books.map(\.title)) failures=\(model.importer.failures)")
                } catch {
                    AppLogger.error("[MacCheck] import folder could not be read", error: error)
                }
            case "tour-done":
                model.onboarding.finish(startingAt: nil)
                GlobalSettings.shared.sourceDisclaimerAccepted = true
            case "source":
                do {
                    let count = try BookSourceStore.shared.importFromJSON(String(contentsOfFile: value, encoding: .utf8))
                    AppLogger.info("[MacCheck] sources imported: \(count)")
                } catch {
                    AppLogger.error("[MacCheck] sources could not be imported", error: error)
                }
            case "online", "shelve":
                do {
                    let book = try await shelveOnlineBook(named: value, in: library)
                    if parts[0] == "online" { openWindow(id: MacWindowID.book, value: MacBookWindowTarget.shelfBook(book)) }
                } catch {
                    AppLogger.error("[MacCheck] online book could not be opened", error: error)
                }
                pause = 5
            case "synced":
                do {
                    try await shelveSyncedBook(named: value, in: library)
                } catch {
                    AppLogger.error("[MacCheck] synced book could not be shelved", error: error)
                }
                pause = 5
            case "rss": RSSStore.shared.seedForTesting()
            case "dark": NSApp.appearance = NSAppearance(named: value == "YES" ? .darkAqua : .aqua)
            case "window":
                let size = value.split(separator: "x").compactMap { Double($0) }
                if size.count == 2 { NSApp.keyWindow?.setContentSize(CGSize(width: size[0], height: size[1])) }
            case "front":
                NSApp.activate(ignoringOtherApps: true)
                NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(value) == true }?.makeKeyAndOrderFront(nil)
            case "shot", "text": pause = 2.5
            // The script finds the element, then the page it opens has to load.
            case "press", "double", "labels": pause = 4
            // What a web page draws: a virtual Mac's screen shows none, Safari's neither.
            case "web":
                await snapshotWebPage(to: URL.temporaryDirectory.appending(path: "\(value).png"))
                pause = 3
            case "wait": pause = Double(value) ?? 1
            case "quit": NSApp.terminate(nil)
            default: open(step, in: model)
            }
            do {
                // convention-allow: timing-wait a Debug tour's pace, for a person to see each page
                try await Task.sleep(for: .seconds(pause))
            } catch {
                return
            }
        }
    }

    private static func snapshotWebPage(to url: URL) async {
        guard let view = NSApp.mainWindow?.contentView, let page = firstSubview(of: WKWebView.self, in: view) else {
            AppLogger.error("[MacCheck] no web page in the window in front")
            return
        }
        do {
            let image = try await page.takeSnapshot(configuration: nil)
            guard let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
            try png.write(to: url)
            AppLogger.info("[MacCheck] web page \(url.path)")
        } catch {
            AppLogger.error("[MacCheck] the web page could not be drawn", error: error)
        }
    }

    /// The book of that name, from the first source that has it.
    private static func shelveOnlineBook(named name: String, in library: BookStore) async throws -> UUID {
        for source in BookSourceStore.shared.sources where source.enabled {
            guard let found = try await BookSourceFetcher.shared.search(query: name, in: source).first(where: { $0.name == name }) else { continue }
            let info = try await BookSourceFetcher.shared.fetchBookInfo(url: found.bookUrl, source: source, knownBook: found)
            let chapters = try await BookSourceFetcher.shared.fetchTOC(tocUrl: info.tocUrl, source: source)
            return library.addOnlineBook(name: info.name, author: info.author, sourceId: source.id, bookInfoURL: found.bookUrl,
                                         tocURL: info.tocUrl, coverUrl: info.coverUrl, chapters: chapters).id
        }
        throw CocoaError(.fileNoSuchFile)
    }

    /// Puts a book on the shelf as the iCloud sync does one added on another device whose cover the
    /// cloud does not have: its record, without its 目錄 or its cover's file.
    private static func shelveSyncedBook(named name: String, in library: BookStore) async throws {
        for source in BookSourceStore.shared.sources where source.enabled {
            guard let found = try await BookSourceFetcher.shared.search(query: name, in: source).first(where: { $0.name == name }) else { continue }
            let info = try await BookSourceFetcher.shared.fetchBookInfo(url: found.bookUrl, source: source, knownBook: found)
            var book = ReadingBook(title: info.name, author: info.author, source: found.bookUrl, contentFilename: "")
            book.isOnline = true
            book.contentPipelineKind = .html
            book.bookSourceId = source.id
            book.bookInfoURL = found.bookUrl
            book.tocURL = info.tocUrl
            book.coverUrl = info.coverUrl
            book.coverImagePath = "\(book.id.uuidString)_cover.jpg"
            // A third of the way through 12 chapters: in the fifth.
            book.currentPosition = 0.34
            let arrived = library.replaceBooksFromSync(library.syncedBooks + [book.strippedForSync()])
            await library.restoreCoversSyncLeftMissing()
            let hasCover = BookStore.showsSavedCover(library.readingBook(id: book.id)?.coverImagePath)
            AppLogger.info("[MacCheck] synced book arrived=\(arrived) chapters=\(library.readingBook(id: book.id)?.onlineChapters?.count ?? 0) cover=\(hasCover)")
            return
        }
        throw CocoaError(.fileNoSuchFile)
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
