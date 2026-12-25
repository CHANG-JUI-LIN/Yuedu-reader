import AppKit
import SwiftUI
import YueduCoreText

/// A key or click that turns the page. Left and right are where the reader pointed; which of
/// them is the next page depends on the book's direction.
enum MacPageTurn {
    case left, right, forward, backward
}

/// The area a book window gives its pages: one page, or two facing ones, and the page number under
/// each (`MacReaderSpread`). It keeps the pages in the middle while the window is being resized,
/// and lays them out again once the resize ends.
///
/// It is the window's first responder, so the arrow keys, Page Up and Down and the space bar turn
/// the page whatever was clicked last in the toolbar; the page views draw and are read by
/// VoiceOver, and take no clicks.
final class MacReaderSurfaceView: NSView {
    private(set) var spread: MacReaderSpread?
    private let pages = [MacReaderPageView(), MacReaderPageView()]
    private let footers = [MacReaderFooterView(), MacReaderFooterView()]
    /// The colour around and under the pages before the first of them shows.
    var emptyBackground: NSColor = .textBackgroundColor {
        didSet { needsDisplay = true }
    }
    /// The size the pages settle at: every size outside a live resize, and the last one when a
    /// live resize ends.
    var onSizeSettled: ((CGSize) -> Void)?
    var onTurn: ((MacPageTurn) -> Void)? {
        didSet { for page in pages { page.onTurn = onTurn } }
    }
    var onEnlargeText: (() -> Void)?
    /// The bar over the pages' top margin, shown and hidden by where the pointer is.
    weak var toolbar: MacReaderToolbar?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        for view in pages + footers {
            view.isHidden = true
            addSubview(view)
        }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ newSpread: MacReaderSpread?) {
        guard newSpread?.revision != spread?.revision else { return }
        spread = newSpread
        for index in pages.indices {
            let page = newSpread.flatMap { $0.pages.indices.contains(index) ? $0.pages[index] : nil }
            pages[index].isHidden = page == nil
            footers[index].isHidden = page?.footer == nil
            footers[index].model = page?.footer
            guard let newSpread, let page else { continue }
            pages[index].show(page, in: newSpread)
        }
        placePages()
        needsDisplay = true
        #if DEBUG
        // The pages in the window, not the ones a snapshot draws.
        if case .page = newSpread?.pages.first?.content, window != nil { MacReaderChecks.pageShown(in: self) }
        #endif
    }

    /// Where the pages sit in the window as it is now, which during a live resize is not the size
    /// they were laid out for.
    private func placePages() {
        guard let spread else { return }
        let offset = ((bounds.width - spread.arrangement.viewport.width) / 2).rounded(.down)
        for index in pages.indices {
            let frame = spread.arrangement.frame(ofPage: index, readsRightToLeft: spread.readsRightToLeft)
                .offsetBy(dx: offset, dy: 0)
            pages[index].frame = frame
            footers[index].frame = MacPageArrangement.footerFrame(inPage: frame)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        window.makeFirstResponder(self)
        toolbar?.attach(to: window)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        placePages()
        if !inLiveResize { onSizeSettled?(newSize) }
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        onSizeSettled?(bounds.size)
    }

    override func draw(_ dirtyRect: NSRect) {
        (spread?.colors.background ?? emptyBackground).setFill()
        bounds.fill()
    }

    // MARK: - Turning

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

    /// ⌘= enlarges the text as the menu's ⌘+ does: on most keyboards + is Shift and =, and the menu
    /// answers only to +.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let onEnlargeText, event.charactersIgnoringModifiers == "=",
              event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command else {
            return super.performKeyEquivalent(with: event)
        }
        onEnlargeText()
        return true
    }

    /// The pages take no clicks of their own: the window's left and right halves turn.
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    /// Whether the click under way began on the pages, below the bar.
    private var pressBeganOnPages = false

    /// The strip the bar lies in turns no page: a press there moves the window or aims for the bar.
    /// Nor does the press that closes a popover.
    override func mouseDown(with event: NSEvent) {
        pressBeganOnPages = toolbar.map { !$0.isInTopBand(event.locationInWindow) && !$0.closesPanel(event) } ?? true
    }

    /// A press that moved the window reaches the pages as its release alone.
    override func mouseUp(with event: NSEvent) {
        defer { pressBeganOnPages = false }
        let point = convert(event.locationInWindow, from: nil)
        guard pressBeganOnPages, bounds.contains(point) else { return }
        onTurn?(point.x < bounds.midX ? .left : .right)
    }

    // MARK: - The pointer and the toolbar

    override func mouseEntered(with event: NSEvent) { toolbar?.pointerMoved(to: event.locationInWindow) }
    override func mouseMoved(with event: NSEvent) { toolbar?.pointerMoved(to: event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { toolbar?.pointerLeft() }

    // MARK: - VoiceOver

    /// The pages in reading order, each followed by its page number: in a book that reads right to
    /// left the first page is the one on the right.
    override func accessibilityChildren() -> [Any]? {
        zip(pages, footers).flatMap { [$0, $1] as [NSView] }.filter { !$0.isHidden }
    }

    #if DEBUG
    /// Draws the pages into a PNG at `url` (`-mac-snapshot-page`), as they draw on screen.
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
}

/// One page of the book, drawn by AppKit from the browser engine's display list: the same
/// drawing the iOS page view does (`ReaderDisplayListDrawer`), in a flipped view so the
/// list's top-left origin is the view's.
///
/// VoiceOver reads the page as text: its value is what the page says, read again when the page
/// turns, and its actions turn to the next or the previous page.
final class MacReaderPageView: NSView {
    private var content: BrowserPageContent?
    private var textColor: NSColor = .textColor
    var onTurn: ((MacPageTurn) -> Void)?

    override var isFlipped: Bool { true }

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

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ page: MacReaderSpread.Page, in spread: MacReaderSpread) {
        content = page.content
        textColor = spread.colors.text
        needsDisplay = true
        let text = switch page.content {
        case .page: page.text
        case .message(let title, let text, _): title.isEmpty ? text : "\(title)，\(text)"
        case .loading(let title, _): title
        }
        guard text != (accessibilityValue() as? String) else { return }
        // The page VoiceOver reads changed: it reads the new one.
        setAccessibilityValue(text)
        NSAccessibility.post(element: self, notification: .valueChanged)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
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
            .foregroundColor: textColor,
            .paragraphStyle: paragraph,
        ])
        if let text {
            lines.append(NSAttributedString(string: "\n\n" + text, attributes: [
                .font: NSFont.preferredFont(forTextStyle: .body),
                .foregroundColor: textColor,
                .paragraphStyle: paragraph,
            ]))
        }
        let margin = MacPageArrangement.pageMargins.left
        let width = max(0, bounds.width - 2 * margin)
        let height = lines.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                        options: [.usesLineFragmentOrigin, .usesFontLeading]).height
        lines.draw(with: CGRect(x: margin, y: (bounds.height - height) / 2, width: width, height: height),
                   options: [.usesLineFragmentOrigin, .usesFontLeading])
    }
}

/// The page number under a page, drawn as the iOS reader draws its footer (`ReaderBarRenderer`).
/// VoiceOver reads what it says with the names of its parts.
final class MacReaderFooterView: NSView {
    var model: ReaderBarRenderModel? {
        didSet {
            guard model != oldValue else { return }
            setAccessibilityValue(model?.accessibilityValue)
            needsDisplay = true
        }
    }

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(localized("閱讀進度"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let model, let context = NSGraphicsContext.current?.cgContext else { return }
        ReaderBarRenderer.draw(model, in: bounds, canvasHeight: bounds.height, context: context)
    }
}

/// The pages in SwiftUI.
struct MacReaderSurface: NSViewRepresentable {
    let spread: MacReaderSpread?
    let emptyBackground: NSColor
    var toolbar: MacReaderToolbar?
    var onSizeSettled: (CGSize) -> Void = { _ in }
    var onTurn: (MacPageTurn) -> Void = { _ in }
    var onEnlargeText: () -> Void = {}

    func makeNSView(context: Context) -> MacReaderSurfaceView {
        let view = MacReaderSurfaceView(frame: .zero)
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: MacReaderSurfaceView, context: Context) {
        if view.emptyBackground != emptyBackground { view.emptyBackground = emptyBackground }
        view.toolbar = toolbar
        view.onSizeSettled = onSizeSettled
        view.onTurn = onTurn
        view.onEnlargeText = onEnlargeText
        view.show(spread)
    }
}
