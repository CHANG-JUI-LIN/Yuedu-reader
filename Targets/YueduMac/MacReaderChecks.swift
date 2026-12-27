#if DEBUG
import AppKit

/// Drives an open book from launch arguments and logs what it finds as `[MacCheck]` lines, to
/// check a reader window from the command line. Debug builds only.
///
/// `-mac-check-commands YES`: once the first page shows, logs what VoiceOver reads and its actions,
/// turns with the action 下一頁, then logs the 控制項目 menu's 下一頁 and turns with it too when it is
/// enabled (only with the app in front). Each turn shows in the page snapshots.
///
/// `-mac-check-steps "<step>,<step>…"`: runs the steps one after another, each once the pages have
/// settled from the one before:
/// - `turn`, `back`: a page forward or back. `spine:<n>`: opens that chapter.
///   `spine-turn:<n>`: opens it and turns a page forward before it is laid out.
/// - `scroll:YES|NO`: 捲動 or 翻頁. `theme:<ReaderTheme>`, `two:YES|NO`, `size:<points>`: changes 閱讀背景, 雙頁 or 字體大小.
/// - `key:<character>`: presses ⌘ and the character, for the window and then the menu bar (`key:shift+`
///   with ⇧). SwiftUI brings the menu bar's items up to date for a key from the keyboard, and not for
///   this one, which finds them as they were: `type` is what a reader's key does.
/// - `front`: brings the app to the front, which the menus' shortcuts and full screen need.
/// - `window:<width>x<height>`: gives the window that size. `fullscreen`: enters or leaves full screen.
/// - `pointer:top`, `pointer:page`: tells the pages the pointer is there, without moving it.
/// - `contents`, `bookmarks`, `notes`, `appearance`, `search`, `close`: opens a popover, or closes the
///   one open, a note included.
/// - `sheet:<name>`: opens settings, translation, assistant, detail or an item of 書籍
///   (`ReaderSecondaryAction.ID`'s raw value). `narration`: opens 語音朗讀.
/// - `drag:<text>`: selects the text's first appearance on the pages with the mouse's own events.
///   `click:<text>`: clicks its middle. `point:<x>x<y>`: clicks the button there in a picture of the
///   screen, in points from its top left. None of them moves the pointer.
/// - `menu:<text>|<title>`: right-clicks the text and picks the item with that title.
/// - `edit:<title>`: picks an item of the menu bar by its title. `menus`: logs the menu bar's items.
/// - `note:<text>`: types into the open note. `note-delete`: presses its trash button.
///   `find:<text>`: searches the book for it.
///   `hit:<n>`: goes to a result. `escape`: presses Esc.
/// - `menu-escape`: puts the Esc key in the app's queue, where an open menu reads it. `menu-submenu`:
///   puts ↓ and → there, which open the submenu of its first item.
/// - `pro:YES|NO`: as if the reader had Pro, or not (`-mac-check-pro YES` from the start).
/// - `answer:<title>`: presses a button of the alert over the window.
/// - `log`: logs the pages shown, their footers, the toolbar and what is marked, selected and found.
/// - `snap:<path>`: draws the window, toolbar included, into a PNG, and an open popover into
///   `<path>-popover.png`.
/// - `shot:<name>`: leaves everything as it is for a moment, for `scripts/mac_check.sh` to take a
///   picture of the screen. `type:<character>`: the script types ⌘ and the character
///   (`type:shift+` with ⇧) on the keyboard. `app:<name>`: it brings another app to the front.
///   `quit`: quits the app.
@MainActor
enum MacReaderChecks {
    private static var checksCommands = UserDefaults.standard.bool(forKey: "mac-check-commands")
    private static var steps = (UserDefaults.standard.string(forKey: "mac-check-steps") ?? "")
        .split(separator: ",").map(String.init)
    private static var timer: Timer?
    /// When the step after a `shot`, a `type` or an `app` runs.
    private static var resumes = Date.distantPast

    static func pageShown(in surface: MacReaderTextView) {
        guard checksCommands else { return }
        checksCommands = false
        // Out of the SwiftUI update that set the page.
        DispatchQueue.main.async { checkCommands(surface) }
    }

    /// The book in the window in front runs the steps.
    static func run(_ reader: MacReaderSession, _ appearance: MacReaderAppearance) {
        guard !steps.isEmpty, timer == nil else { return }
        let checks = Timer(timeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard Date.now >= resumes, let surface = surface(), reader.isSettled(in: surface.bounds.size),
                      reader.search.phase != .searching else { return }
                guard !steps.isEmpty else {
                    timer?.invalidate()
                    return
                }
                perform(steps.removeFirst(), reader, appearance, surface)
                // Written to a file, the log would otherwise wait for its buffer to fill.
                fflush(nil)
            }
        }
        // While a menu is open too.
        RunLoop.main.add(checks, forMode: .common)
        timer = checks
    }

    private static func surface() -> MacReaderTextView? {
        NSApp.windows.lazy.compactMap { $0.contentView.flatMap { find(MacReaderTextView.self, in: $0) } }.first
    }

    private static func find<View: NSView>(_ type: View.Type, in view: NSView, where isWanted: (View) -> Bool = { _ in true }) -> View? {
        if let view = view as? View, isWanted(view) { return view }
        for subview in view.subviews {
            if let found = find(type, in: subview, where: isWanted) { return found }
        }
        return nil
    }

    // MARK: - The mouse and the menus

    /// The first line of `text`'s first appearance on the pages shown.
    private static func line(of text: String, _ reader: MacReaderSession) -> CGRect? {
        guard let areas = reader.textView?.textAreas else { return nil }
        let line = areas.lazy.compactMap { area -> CGRect? in
            var from = 0
            while from < area.chapter.text.length {
                let range = area.chapter.text.range(of: text, range: NSRange(location: from, length: area.chapter.text.length - from))
                guard range.location != NSNotFound else { return nil }
                if let line = [area].rects(of: MacReaderTextRange(spineIndex: area.chapter.spineIndex, range: range)).first { return line }
                from = NSMaxRange(range)
            }
            return nil
        }.first
        if line == nil { AppLogger.error("[MacCheck] \(text) is not on the pages") }
        return line
    }

    private static func event(_ type: NSEvent.EventType, at point: CGPoint, _ surface: MacReaderTextView) -> NSEvent? {
        guard let window = surface.window else { return nil }
        return NSEvent.mouseEvent(with: type, location: surface.convert(point, to: nil), modifierFlags: [],
                                  timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                  context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
    }

    private static func mouse(_ type: NSEvent.EventType, at point: CGPoint, _ surface: MacReaderTextView) {
        if let event = event(type, at: point, surface) { surface.window?.sendEvent(event) }
    }

    private static func titles(_ menu: NSMenu) -> [String] {
        menu.items.flatMap { [$0.isSeparatorItem ? "—" : $0.title] + ($0.submenu.map(titles) ?? []) }
    }

    /// Picks the item called `title` in `menu` or in a menu under it.
    private static func pick(_ title: String, in menu: NSMenu?) {
        func item(in menu: NSMenu) -> (NSMenu, Int)? {
            if let index = menu.items.firstIndex(where: { $0.title == title && $0.submenu == nil }) { return (menu, index) }
            return menu.items.lazy.compactMap { $0.submenu.flatMap(item) }.first
        }
        guard let menu, let (owner, index) = item(in: menu) else {
            AppLogger.error("[MacCheck] no menu item \(title)")
            return
        }
        // As opening it does.
        owner.delegate?.menuNeedsUpdate?(owner)
        AppLogger.info("[MacCheck] pick \(title) enabled=\(owner.items[index].isEnabled) key=\(owner.items[index].keyEquivalent)")
        if owner.items[index].isEnabled { owner.performActionForItem(at: index) }
    }

    private static func perform(_ step: String, _ reader: MacReaderSession, _ appearance: MacReaderAppearance,
                                _ surface: MacReaderTextView) {
        guard let window = surface.window else { return }
        let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
        let value = parts.count > 1 ? parts[1] : ""
        AppLogger.info("[MacCheck] step \(step)")
        switch parts[0] {
        case "turn": surface.onTurn?(.forward)
        case "back": surface.onTurn?(.backward)
        case "spine": Task { await reader.open(.chapterStart(Int(value) ?? 0)) }
        case "spine-turn":
            Task { await reader.open(.chapterStart(Int(value) ?? 0)) }
            // Runs once the one above waits for the chapter.
            Task { reader.turn(by: 1) }
        case "theme": if let theme = ReaderTheme(rawValue: value) { appearance.pick(theme) }
        case "scroll": GlobalSettings.shared.scrollMode = value == "YES"
        case "two": appearance.allowsTwoPages = value == "YES"
        case "size": appearance.stepFontSize(by: CGFloat(Double(value) ?? 18) - appearance.fontSize)
        case "key": press(value, in: window)
        case "front":
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        case "window":
            let size = value.split(separator: "x").compactMap { Double($0) }
            if size.count == 2 { window.setContentSize(CGSize(width: size[0], height: size[1])) }
        case "fullscreen": window.toggleFullScreen(nil)
        case "pointer":
            let y = value == "top" ? surface.bounds.maxY - 10 : surface.bounds.midY
            if let event = NSEvent.mouseEvent(with: .mouseMoved, location: CGPoint(x: surface.bounds.midX, y: y),
                                              modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                              context: nil, eventNumber: 0, clickCount: 0, pressure: 0) {
                surface.mouseMoved(with: event)
            }
        case "contents": reader.openPanel = .contents
        case "bookmarks": reader.openPanel = .bookmarks
        case "notes": reader.openPanel = .notes
        case "appearance": reader.openPanel = .appearance
        case "search": reader.openPanel = .search
        case "close": (reader.openPanel, reader.openNote, reader.sheet, reader.bookSheet, reader.picture) = (nil, nil, nil, nil, nil)
        case "sheet":
            switch value {
            case "settings": reader.sheet = .settings
            case "translation": reader.openTranslation()
            case "assistant": reader.openAssistant()
            case "detail": reader.openWorkDetail()
            default: ReaderSecondaryAction.ID(rawValue: value).map(reader.perform)
            }
        case "narration": reader.openPanel = .narration
        case "drag":
            guard let line = line(of: value, reader) else { return }
            // From just inside its first character to just inside its last one's far side.
            let isVertical = line.height > line.width
            mouse(.leftMouseDown, at: CGPoint(x: isVertical ? line.midX : line.minX + 1, y: isVertical ? line.minY + 1 : line.midY), surface)
            for type in [NSEvent.EventType.leftMouseDragged, .leftMouseUp] {
                mouse(type, at: CGPoint(x: isVertical ? line.midX : line.maxX - 1, y: isVertical ? line.maxY - 1 : line.midY), surface)
            }
        case "click":
            guard let line = line(of: value, reader) else { return }
            // Out of the timer, which has to run on while a menu the click opened is up.
            DispatchQueue.main.async {
                mouse(.leftMouseDown, at: CGPoint(x: line.midX, y: line.midY), surface)
                mouse(.leftMouseUp, at: CGPoint(x: line.midX, y: line.midY), surface)
            }
        case "menu":
            let names = value.split(separator: "|").map(String.init)
            guard names.count == 2, let line = line(of: names[0], reader),
                  let event = event(.rightMouseDown, at: CGPoint(x: line.midX, y: line.midY), surface) else { return }
            let menu = surface.menu(for: event)
            AppLogger.info("[MacCheck] menu=\(menu.map(titles) ?? [])")
            pick(names[1], in: menu)
        case "edit":
            pick(value, in: NSApp.mainMenu)
        case "menus":
            for menu in (NSApp.mainMenu?.items ?? []).compactMap({ $0.submenu }) {
                menu.delegate?.menuNeedsUpdate?(menu)
                let items = menu.items.filter { !$0.isSeparatorItem }.map {
                    "\($0.title) \($0.keyEquivalent)/\($0.keyEquivalentModifierMask.rawValue >> 17) \($0.isEnabled)"
                }
                AppLogger.info("[MacCheck] menu \(menu.title): \(items)")
            }
        case "point":
            let place = value.split(separator: "x").compactMap { Double($0) }
            if place.count == 2 { click(CGPoint(x: place[0], y: place[1])) }
        case "note": reader.openNote?.text = value
        case "pro": reader.pro.debugIsProActive = value == "YES"
        case "note-delete": reader.deleteOpenNote()
        case "find": reader.runSearch(value)
        case "hit": reader.openSearchHit(at: Int(value) ?? 0)
        case "escape", "menu-escape":
            if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                            windowNumber: window.windowNumber, context: nil, characters: "\u{1B}",
                                            charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53) {
                parts[0] == "escape" ? window.sendEvent(event) : NSApp.postEvent(event, atStart: false)
            }
        case "menu-submenu":
            for (key, code) in [(NSEvent.SpecialKey.downArrow, 125), (.rightArrow, 124)] as [(NSEvent.SpecialKey, UInt16)] {
                let character = String(key.unicodeScalar)
                if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function], timestamp: 0,
                                                windowNumber: window.windowNumber, context: nil, characters: character,
                                                charactersIgnoringModifiers: character, isARepeat: false, keyCode: code) {
                    NSApp.postEvent(event, atStart: false)
                }
            }
        case "answer":
            let button = window.attachedSheet?.contentView.flatMap { find(NSButton.self, in: $0) { $0.title == value } }
            AppLogger.info("[MacCheck] alert button \(value) found=\(button != nil)")
            button?.performClick(nil)
        case "shot", "type", "app", "press", "double", "labels", "text": resumes = .now + 3
        case "quit": NSApp.terminate(nil)
        case "log":
            log(surface, window)
            log(reader)
        case "snap":
            snapshot(window, to: URL(fileURLWithPath: value))
            popovers.first.map { snapshot($0, to: URL(fileURLWithPath: value + "-popover.png")) }
        default: AppLogger.error("[MacCheck] unknown step \(step)")
        }
    }

    /// Where the keys are on an ANSI keyboard: AppKit matches some shortcuts by the key itself.
    private static let keyCodes: [String: UInt16] = ["=": 24, "+": 24, "-": 27, "0": 29, "t": 17, "d": 2, "f": 3,
                                                     "g": 5, "n": 45, "c": 8, "[": 33]

    private static func press(_ key: String, in window: NSWindow) {
        let shift = key.hasPrefix("shift") && key.count > 5
        let character = shift ? String(key.dropFirst(5)) : key
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? [.command, .shift] : .command,
                                     timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                     characters: character, charactersIgnoringModifiers: character, isARepeat: false,
                                     keyCode: keyCodes[character] ?? 0)
        // The window's views are asked first, then the menu bar, as AppKit does for a real key.
        let taken = event.map {
            window.performKeyEquivalent(with: $0) || NSApp.mainMenu?.performKeyEquivalent(with: $0) == true
        } ?? false
        AppLogger.info("[MacCheck] ⌘\(key) taken=\(taken) active=\(NSApp.isActive) size=\(ReaderConfig.shared.fontSize)")
    }

    /// Clicks what the window in front shows at `point` of the screen's picture. A button reads the
    /// rest of its click from the app's queue.
    private static func click(_ point: CGPoint) {
        guard let screen = NSScreen.screens.first else { return }
        let place = CGPoint(x: point.x, y: screen.frame.height - point.y)
        let number = NSWindow.windowNumber(at: place, belowWindowWithWindowNumber: 0)
        guard let window = NSApp.window(withWindowNumber: number) else {
            AppLogger.error("[MacCheck] no window of the app at \(point)")
            return
        }
        AppLogger.info("[MacCheck] click in \(window.className)")
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: window.convertPoint(fromScreen: place), modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: number,
                                           context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            if let event { NSApp.postEvent(event, atStart: false) }
        }
    }

    private static func log(_ surface: MacReaderTextView, _ window: NSWindow) {
        let children = (surface.accessibilityChildren() ?? []).compactMap { $0 as? NSView }
        for child in children {
            let text = (child.accessibilityValue() as? String ?? "").replacingOccurrences(of: "\n", with: "⏎")
            AppLogger.info("[MacCheck] \(type(of: child)) frame=\(child.frame) label=\(child.accessibilityLabel() ?? "") value=\(text.prefix(40))")
        }
        let bar = window.standardWindowButton(.closeButton)?.superview?.superview
        AppLogger.info("[MacCheck] window=\(window.windowNumber) content=\(surface.bounds.size) bar=\(bar.map { "\(type(of: $0)) hidden=\($0.isHidden) alpha=\($0.alphaValue) height=\($0.frame.height)" } ?? "none") fullScreen=\(window.styleMask.contains(.fullScreen)) appearance=\(window.effectiveAppearance.name.rawValue) popovers=\(popovers.map { "\($0.frame.size)" })")
    }

    private static func log(_ reader: MacReaderSession) {
        let marks = reader.marks
        let notes = (marks?.highlights ?? []).map { "\($0.kind.rawValue)/\($0.annotationColor?.rawValue ?? "")/\($0.excerpt.prefix(12))/\($0.note)" }
        AppLogger.info("[MacCheck] place=\(reader.position.spineIndex)-\(reader.position.charOffset) bookmarked=\(reader.isBookmarked) bookmarks=\((marks?.bookmarks ?? []).map { "\($0.position.spineIndex)-\($0.position.charOffset)/\($0.excerpt.prefix(12))" }) highlights=\(notes)")
        AppLogger.info("[MacCheck] selected=\(reader.selectedText ?? "none") panel=\(reader.openPanel.map { "\($0)" } ?? "none") note=\(reader.openNote.map { "\($0.text)/editable=\($0.isEditable)" } ?? "none") asks=\(reader.annotationToDelete != nil) sheet=\(reader.sheet.map { "\($0)" } ?? "none") pro=\(reader.pro.isProActive) copied=\(NSPasteboard.general.string(forType: .string)?.prefix(40) ?? "")")
        AppLogger.info("[MacCheck] hits=\(reader.search.hits.count) at=\(reader.search.currentHitIndex.map(String.init) ?? "none") washed=\(reader.searchHit.map { "\($0.spineIndex)-\($0.range)" } ?? "none") returns=\(reader.returnPlaces.count) chip=\(reader.turnsShowingReturn)")
    }

    private static var popovers: [NSWindow] {
        NSApp.windows.filter { $0.isVisible && $0.className.contains("Popover") }
    }

    private static func snapshot(_ window: NSWindow, to url: URL) {
        guard let frame = window.contentView?.superview,
              let bitmap = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { return }
        frame.cacheDisplay(in: frame.bounds, to: bitmap)
        do {
            try bitmap.representation(using: .png, properties: [:])?.write(to: url)
        } catch {
            AppLogger.error("Window snapshot could not be written", error: error, context: ["file": url.lastPathComponent])
        }
    }

    private static func checkCommands(_ surface: MacReaderTextView) {
        guard let page = surface.accessibilityChildren()?.first as? MacReaderPageView else { return }
        let value = (page.accessibilityValue() as? String) ?? ""
        let actions = (page.accessibilityCustomActions() ?? []).map(\.name)
        AppLogger.info("[MacCheck] page role=\(page.accessibilityRole()?.rawValue ?? "nil") value=\(value.prefix(40)) actions=\(actions)")
        _ = page.accessibilityCustomActions()?.first { $0.name == localized("下一頁") }?.handler?()
        // The menu reads the book of the window in front: an app opened in the background has none,
        // and its items stay disabled until the app comes to the front.
        let controlsMenu = NSApp.mainMenu?.items.first { $0.title == localized("Mac.ControlsMenu") }?.submenu
        guard let controlsMenu, let index = controlsMenu.items.firstIndex(where: { $0.title == localized("下一頁") }) else {
            AppLogger.error("[MacCheck] no 下一頁 in the 控制項目 menu")
            return
        }
        controlsMenu.update()
        let item = controlsMenu.items[index]
        AppLogger.info("[MacCheck] app active=\(NSApp.isActive) menu 下一頁 enabled=\(item.isEnabled) key=\(item.keyEquivalent.unicodeScalars.map(\.value)) modifiers=\(item.keyEquivalentModifierMask.rawValue)")
        if item.isEnabled { controlsMenu.performActionForItem(at: index) }
    }
}
#endif
