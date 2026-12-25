import AppKit
import Combine

/// Shows and hides a book window's title bar, toolbar and window buttons together: hidden once the
/// reader turns a page, back when the pointer reaches the top of the window (`MacReaderSurfaceView`),
/// and up for as long as one of its popovers is open. The bar lies over the page's top margin
/// (`MacPageArrangement`), so neither moves the text.
///
/// VoiceOver keeps it up: a hidden bar has no buttons to find. In full screen the system keeps the
/// bar in a window of its own and shows it at the top edge itself
/// (`windowToolbarFullScreenVisibility`), so it is left alone there.
@MainActor
final class MacReaderToolbar {
    private weak var window: NSWindow?
    private var observations: [Any] = []
    private var isShown = true
    private var isFullScreen = false
    private var pointerIsAtTop = false
    /// The reader has turned a page: until then the bar of a book just opened stays up.
    private var isReading = false

    /// The bar lies over the top of the pages: not while it is hidden, nor in full screen, where it
    /// comes in a window of its own.
    private(set) var coversPages = true {
        didSet {
            if coversPages != oldValue { onCoversPages?(coversPages) }
        }
    }
    var onCoversPages: ((Bool) -> Void)?

    /// One of the toolbar's popovers is open, or about to be: the bar is back before SwiftUI shows
    /// the popover from its button.
    var panelIsOpen = false {
        didSet {
            guard panelIsOpen != oldValue else { return }
            if !panelIsOpen { panelClosedAt = NSApp.currentEvent?.timestamp }
            // The popover covered the page: the pointer may have left the top under it.
            if !panelIsOpen, let window { pointerIsAtTop = isInTopBand(window.mouseLocationOutsideOfEventStream) }
            update()
        }
    }

    /// A note is open beside its text. It hangs from the page, so the bar stays as it is.
    var noteIsOpen = false {
        didSet {
            if oldValue, !noteIsOpen { panelClosedAt = NSApp.currentEvent?.timestamp }
        }
    }

    /// The time of the event that closed the last popover. AppKit closes one for a press outside it,
    /// then hands the pages that same press.
    private var panelClosedAt: TimeInterval?

    /// Whether `press` is the one that closes, or just closed, one of the toolbar's popovers or a
    /// note.
    func closesPanel(_ press: NSEvent) -> Bool {
        panelIsOpen || noteIsOpen || panelClosedAt == press.timestamp
    }

    /// The window the pages are in. Its notifications stop with this object, which the reader owns.
    func attach(to window: NSWindow) {
        guard window !== self.window else { return }
        self.window = window
        window.titlebarSeparatorStyle = .none
        isFullScreen = window.styleMask.contains(.fullScreen)
        observations = [
            window.observeNotification(NSWindow.willEnterFullScreenNotification) { [weak self] in
                self?.isFullScreen = true
                self?.update()
            },
            window.observeNotification(NSWindow.didExitFullScreenNotification) { [weak self] in
                self?.isFullScreen = false
                self?.update()
            },
            NSWorkspace.shared.observe(\.isVoiceOverEnabled) { [weak self] _, _ in
                Task { @MainActor in self?.update() }
            },
        ]
        update()
    }

    /// The pointer moved over the pages, to `point` in the window.
    func pointerMoved(to point: CGPoint) {
        setPointerIsAtTop(isInTopBand(point))
    }

    /// The pointer left the pages. Onto a menu over them, such as the zoom button's, it is still
    /// using the bar; onto another window, such as another book's, it is not.
    func pointerLeft() {
        guard let window else { return }
        let pointer = NSEvent.mouseLocation
        let number = NSWindow.windowNumber(at: pointer, belowWindowWithWindowNumber: 0)
        if window.frame.contains(pointer), Self.floatsOverWindows(number) { return }
        setPointerIsAtTop(false)
    }

    /// Whether window `number` lies above every app's ordinary windows, as a menu does. The system
    /// draws the zoom button's menu from a process of its own, so this app has no `NSWindow` for it.
    private static func floatsOverWindows(_ number: Int) -> Bool {
        guard let id = CGWindowID(exactly: number),
              let windows = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[CFString: Any]],
              let level = windows.first?[kCGWindowLayer] as? Int else { return false }
        return level > NSWindow.Level.normal.rawValue
    }

    private func setPointerIsAtTop(_ isAtTop: Bool) {
        guard isAtTop != pointerIsAtTop else { return }
        pointerIsAtTop = isAtTop
        update()
    }

    /// The reader turned a page: the bar goes, wherever the pointer rests, until it next moves
    /// along the top.
    func pageTurned() {
        isReading = true
        pointerIsAtTop = false
        update()
    }

    /// Whether `point` is in the band of the window the bar lies in.
    func isInTopBand(_ point: CGPoint) -> Bool {
        guard let content = window?.contentView else { return false }
        return content.frame.contains(point) && point.y >= content.frame.maxY - MacPageArrangement.pageMargins.top
    }

    private func update() {
        defer { coversPages = isShown && !isFullScreen }
        let shows = !isReading || pointerIsAtTop || panelIsOpen || isFullScreen
            || NSWorkspace.shared.isVoiceOverEnabled
        guard shows != isShown, window != nil else { return }
        guard let bar = titlebar else {
            AppLogger.error("Mac reader found no title bar to hide")
            return
        }
        isShown = shows
        #if DEBUG
        AppLogger.info("[MacCheck] toolbar shown=\(shows)")
        #endif
        if shows { bar.isHidden = false }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            bar.animator().alphaValue = shows ? 1 : 0
        } completionHandler: { [weak self] in
            // Hidden, not only clear: a clear bar would still take clicks and keep its buttons in
            // the accessibility tree.
            MainActor.assumeIsolated {
                if self?.isShown == false { bar.isHidden = true }
            }
        }
    }

    /// The view that holds the window's title bar, toolbar and buttons: AppKit names no such view,
    /// so it is reached from the close button. Nil when what is found there also holds the pages.
    private var titlebar: NSView? {
        guard let window, let content = window.contentView,
              let bar = window.standardWindowButton(.closeButton)?.superview?.superview,
              !content.isDescendant(of: bar) else { return nil }
        return bar
    }
}

private extension NSWindow {
    /// Calls `body` on the main actor each time this window posts `name`, until the returned
    /// observer goes.
    func observeNotification(_ name: Notification.Name, _ body: @escaping @MainActor () -> Void) -> Any {
        NotificationCenter.default.publisher(for: name, object: self).sink { _ in
            MainActor.assumeIsolated(body)
        }
    }
}
