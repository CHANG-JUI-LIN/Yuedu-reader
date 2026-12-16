import AppKit
import SwiftUI
import YueduCoreText

/// A key or click that turns the page. Left and right are where the reader pointed; which of
/// them is the next page depends on the book's direction.
enum MacPageTurn {
    case left, right, forward, backward
}

/// One page of the book, drawn by AppKit from the browser engine's display list: the same
/// drawing the iOS page view does (`ReaderDisplayListDrawer`), in a flipped view so the
/// list's top-left origin is the view's.
///
/// The page is the window's first responder, so the arrow keys, Page Up and Down and the space
/// bar turn it whatever was clicked last in the toolbar.
///
/// VoiceOver reads the page as text: its value is what the page says, read again when the page
/// turns, and its actions turn to the next or the previous page.
final class MacReaderPageView: NSView {
    var content: BrowserPageContent? {
        didSet {
            needsDisplay = true
            accessibilityTextChanged()
            #if DEBUG
            // The page in the window, not the one a snapshot draws.
            if case .page = content, window != nil, Self.checksCommands {
                Self.checksCommands = false
                // Out of the SwiftUI update that set the page.
                DispatchQueue.main.async { [weak self] in self?.runCommandCheck() }
            }
            #endif
        }
    }
    var pageBackground: NSColor = .textBackgroundColor {
        didSet { needsDisplay = true }
    }
    var messageColor: NSColor = .secondaryLabelColor
    /// The page's text for VoiceOver.
    var pageText: String = "" {
        didSet { accessibilityTextChanged() }
    }
    /// The size the page settles at: every size outside a live resize, and the last one when a
    /// live resize ends. The book is laid out again at it; during the drag the page keeps its
    /// layout.
    var onSizeSettled: ((CGSize) -> Void)?
    var onTurn: ((MacPageTurn) -> Void)?
    /// The view's appearance changed (light, dark).
    var onAppearanceChange: ((NSAppearance) -> Void)?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?(effectiveAppearance)
    }

    override func keyDown(with event: NSEvent) {
        let turn: MacPageTurn? = switch event.specialKey {
        case .leftArrow: .left
        case .rightArrow: .right
        case .pageDown: .forward
        case .pageUp: .backward
        default:
            event.charactersIgnoringModifiers == " "
                ? (event.modifierFlags.contains(.shift) ? .backward : .forward) : nil
        }
        guard let turn else {
            super.keyDown(with: event)
            return
        }
        onTurn?(turn)
    }

    /// A click on the page's left or right half.
    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point) else { return }
        onTurn?(point.x < bounds.midX ? .left : .right)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if !inLiveResize { onSizeSettled?(newSize) }
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        onSizeSettled?(bounds.size)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: localized("下一頁")) { [weak self] in
                self?.onTurn?(.forward)
                return self != nil
            },
            NSAccessibilityCustomAction(name: localized("上一頁")) { [weak self] in
                self?.onTurn?(.backward)
                return self != nil
            },
        ])
    }

    /// The page VoiceOver reads changed: it reads the new one.
    private func accessibilityTextChanged() {
        let text = accessibilityText
        guard text != (accessibilityValue() as? String) else { return }
        setAccessibilityValue(text)
        NSAccessibility.post(element: self, notification: .valueChanged)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        pageBackground.setFill()
        bounds.fill()
        switch content {
        case .page(let list, _):
            ReaderDisplayListDrawer.draw(list, in: context)
        case .message(let title, let text, _):
            drawCentered(title: title, text: text)
        case .loading(let title, _):
            drawCentered(title: title, text: nil)
        case nil:
            break
        }
    }

    /// A chapter's title, and what the page says under it, in the middle of the page.
    private func drawCentered(title: String, text: String?) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let lines = NSMutableAttributedString(string: title, attributes: [
            .font: NSFont.preferredFont(forTextStyle: .title2),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph,
        ])
        if let text {
            lines.append(NSAttributedString(string: "\n\n" + text, attributes: [
                .font: NSFont.preferredFont(forTextStyle: .body),
                .foregroundColor: messageColor,
                .paragraphStyle: paragraph,
            ]))
        }
        let width = max(0, bounds.width - 80)
        let height = lines.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                        options: [.usesLineFragmentOrigin, .usesFontLeading]).height
        lines.draw(with: CGRect(x: 40, y: (bounds.height - height) / 2, width: width, height: height),
                   options: [.usesLineFragmentOrigin, .usesFontLeading])
    }

    #if DEBUG
    /// `-mac-check-commands YES`: once the first page shows, logs what VoiceOver reads and its
    /// actions, turns with the action 下一頁, then logs the 控制項目 menu's 下一頁 and turns with it too
    /// when it is enabled (only with the app in front). Each turn shows in the page snapshots.
    private static var checksCommands = UserDefaults.standard.bool(forKey: "mac-check-commands")

    private func runCommandCheck() {
        let value = (accessibilityValue() as? String) ?? ""
        let actions = (accessibilityCustomActions() ?? []).map(\.name)
        AppLogger.info("[MacCheck] page role=\(accessibilityRole()?.rawValue ?? "nil") value=\(value.prefix(40)) actions=\(actions)")
        _ = accessibilityCustomActions()?.first { $0.name == localized("下一頁") }?.handler?()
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

    /// Draws the page into a PNG at `url` (`-mac-snapshot-page`), as it draws on screen.
    func writeSnapshot(to url: URL) {
        guard bounds.width > 0, let bitmap = bitmapImageRepForCachingDisplay(in: bounds) else { return }
        cacheDisplay(in: bounds, to: bitmap)
        do {
            try bitmap.representation(using: .png, properties: [:])?.write(to: url)
        } catch {
            AppLogger.error("Page snapshot could not be written", error: error, context: ["file": url.lastPathComponent])
        }
    }
    #endif

    private var accessibilityText: String {
        switch content {
        case .page: pageText
        case .message(let title, let text, _): title.isEmpty ? text : "\(title)，\(text)"
        case .loading(let title, _): title
        case nil: ""
        }
    }
}

/// The page view in SwiftUI.
struct MacReaderPage: NSViewRepresentable {
    let content: BrowserPageContent?
    let pageText: String
    var background: NSColor = .textBackgroundColor
    var onSizeSettled: (CGSize) -> Void = { _ in }
    var onTurn: (MacPageTurn) -> Void = { _ in }
    var onAppearanceChange: (NSAppearance) -> Void = { _ in }

    func makeNSView(context: Context) -> MacReaderPageView {
        let view = MacReaderPageView(frame: .zero)
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: MacReaderPageView, context: Context) {
        view.content = content
        view.pageText = pageText
        if view.pageBackground != background { view.pageBackground = background }
        view.onSizeSettled = onSizeSettled
        view.onTurn = onTurn
        view.onAppearanceChange = onAppearanceChange
    }
}
