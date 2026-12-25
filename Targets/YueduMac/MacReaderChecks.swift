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
/// - `theme:<ReaderTheme>`, `two:YES|NO`, `size:<points>`: changes 閱讀背景, 雙頁 or 字體大小.
/// - `key:<character>`: presses ⌘ and the character, for the window and then the menu bar (`key:shift+` with ⇧).
/// - `front`: brings the app to the front, which the menus' shortcuts and full screen need.
/// - `window:<width>x<height>`: gives the window that size. `fullscreen`: enters or leaves full screen.
/// - `pointer:top`, `pointer:page`: tells the pages the pointer is there, without moving it.
/// - `contents`, `appearance`, `close`: opens a popover, or closes both.
/// - `log`: logs the pages shown, their footers and the toolbar.
/// - `snap:<path>`: draws the window, toolbar included, into a PNG, and an open popover into
///   `<path>-popover.png`.
@MainActor
enum MacReaderChecks {
    private static var checksCommands = UserDefaults.standard.bool(forKey: "mac-check-commands")
    private static var steps = (UserDefaults.standard.string(forKey: "mac-check-steps") ?? "")
        .split(separator: ",").map(String.init)
    private static var timer: Timer?

    static func pageShown(in surface: MacReaderSurfaceView) {
        guard checksCommands else { return }
        checksCommands = false
        // Out of the SwiftUI update that set the page.
        DispatchQueue.main.async { checkCommands(surface) }
    }

    /// The book in the window in front runs the steps.
    static func run(_ reader: MacReaderSession, _ appearance: MacReaderAppearance) {
        guard !steps.isEmpty, timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard let surface = surface(), reader.isSettled(in: surface.bounds.size, style: appearance.style) else { return }
                guard !steps.isEmpty else {
                    timer?.invalidate()
                    return
                }
                perform(steps.removeFirst(), reader, appearance, surface)
            }
        }
    }

    private static func surface() -> MacReaderSurfaceView? {
        func find(in view: NSView) -> MacReaderSurfaceView? {
            view as? MacReaderSurfaceView ?? view.subviews.lazy.compactMap(find).first
        }
        return NSApp.windows.lazy.compactMap { $0.contentView.flatMap(find) }.first
    }

    private static func perform(_ step: String, _ reader: MacReaderSession, _ appearance: MacReaderAppearance,
                                _ surface: MacReaderSurfaceView) {
        guard let window = surface.window else { return }
        let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
        let value = parts.count > 1 ? parts[1] : ""
        AppLogger.info("[MacCheck] step \(step)")
        switch parts[0] {
        case "turn": surface.onTurn?(.forward)
        case "back": surface.onTurn?(.backward)
        case "spine": Task { await reader.openChapter(Int(value) ?? 0) }
        case "spine-turn":
            Task { await reader.openChapter(Int(value) ?? 0) }
            // Runs once the one above waits for the chapter.
            Task { reader.turn(by: 1) }
        case "theme": ReaderTheme(rawValue: value).map(appearance.pick)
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
        case "contents": reader.showsContents = true
        case "appearance": reader.showsAppearance = true
        case "close": (reader.showsContents, reader.showsAppearance) = (false, false)
        case "log": log(surface, window)
        case "snap":
            snapshot(window, to: URL(fileURLWithPath: value))
            popovers.first.map { snapshot($0, to: URL(fileURLWithPath: value + "-popover.png")) }
        default: AppLogger.error("[MacCheck] unknown step \(step)")
        }
    }

    /// Where the keys are on an ANSI keyboard: AppKit matches some shortcuts by the key itself.
    private static let keyCodes: [String: UInt16] = ["=": 24, "+": 24, "-": 27, "0": 29, "t": 17]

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
        AppLogger.info("[MacCheck] ⌘\(key) taken=\(taken) active=\(NSApp.isActive) size=\(ReaderFontSizeSetting.stored)")
    }

    private static func log(_ surface: MacReaderSurfaceView, _ window: NSWindow) {
        let children = (surface.accessibilityChildren() ?? []).compactMap { $0 as? NSView }
        for child in children {
            let text = (child.accessibilityValue() as? String ?? "").replacingOccurrences(of: "\n", with: "⏎")
            AppLogger.info("[MacCheck] \(type(of: child)) frame=\(child.frame) label=\(child.accessibilityLabel() ?? "") value=\(text.prefix(40))")
        }
        let bar = window.standardWindowButton(.closeButton)?.superview?.superview
        AppLogger.info("[MacCheck] window=\(window.windowNumber) content=\(surface.bounds.size) bar=\(bar.map { "\(type(of: $0)) hidden=\($0.isHidden) alpha=\($0.alphaValue) height=\($0.frame.height)" } ?? "none") fullScreen=\(window.styleMask.contains(.fullScreen)) appearance=\(window.effectiveAppearance.name.rawValue) popovers=\(popovers.map { "\($0.frame.size)" })")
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

    private static func checkCommands(_ surface: MacReaderSurfaceView) {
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
