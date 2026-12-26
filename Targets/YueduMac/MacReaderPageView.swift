import AppKit
import SwiftUI
import YueduCoreText

/// A key or click that turns the page. Left and right are where the reader pointed; which of
/// them is the next page depends on the book's direction.
enum MacPageTurn {
    case left, right, forward, backward
}

/// The area a book window gives its pages: one page, or two facing ones, with 頁首 and 頁尾 on each
/// (`MacReaderSpread`). It keeps the pages in the middle while the window is being resized, and lays
/// them out again once the resize ends.
///
/// It is the window's first responder, so the arrow keys, Page Up and Down and the space bar turn
/// the page whatever was clicked last in the toolbar; the page views draw and are read by
/// VoiceOver, and take no clicks.
///
/// A click turns the page, over text as well, so a double-click turns two and selects no word: text
/// is selected by dragging over it, and a right-click takes the word under the pointer.
final class MacReaderSurfaceView: NSView, NSMenuItemValidation {
    private(set) var spread: MacReaderSpread?
    private var marks = MacReaderPageMarks()
    private let pages = [MacReaderPageView(), MacReaderPageView()]
    private let markViews = [MacReaderMarksView(), MacReaderMarksView()]
    private let headers = [MacReaderBarView(localized("頁眉")), MacReaderBarView(localized("頁眉"))]
    private let footers = [MacReaderBarView(localized("閱讀進度")), MacReaderBarView(localized("閱讀進度"))]
    private var bars: [ReaderPageBars?] = []
    /// What is around and under the pages before the first of them shows.
    var emptyBackground: MacReaderSpread.Colors? {
        didSet {
            if emptyBackground != oldValue { needsDisplay = true }
        }
    }
    /// The saved background's picture, as it was last read.
    private var picture: (url: URL, image: NSImage?)?
    /// The size the pages settle at: every size outside a live resize, and the last one when a
    /// live resize ends.
    var onSizeSettled: ((CGSize) -> Void)?
    var onTurn: ((MacPageTurn) -> Void)? {
        didSet { for page in pages { page.onTurn = onTurn } }
    }
    var onEnlargeText: (() -> Void)?
    /// The open book, whose text is selected and marked here.
    weak var reader: MacReaderSession?
    /// The bar over the pages' top margin, shown and hidden by where the pointer is.
    weak var toolbar: MacReaderToolbar?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        for view in pages + markViews + headers + footers {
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

    func show(_ newSpread: MacReaderSpread?, marks newMarks: MacReaderPageMarks) {
        let isNewSpread = newSpread?.revision != spread?.revision
        guard isNewSpread || newMarks != marks else { return }
        spread = newSpread
        marks = newMarks
        for index in markViews.indices {
            guard let newSpread, newSpread.pages.indices.contains(index) else {
                markViews[index].isHidden = true
                continue
            }
            markViews[index].isHidden = false
            markViews[index].show(newMarks, onPage: index, of: newSpread)
        }
        guard isNewSpread else { return }
        for index in pages.indices {
            let page = newSpread.flatMap { $0.pages.indices.contains(index) ? $0.pages[index] : nil }
            pages[index].isHidden = page == nil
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

    /// Draws 頁首 and 頁尾 on the pages shown.
    func show(_ newBars: [ReaderPageBars?]) {
        guard newBars != bars else { return }
        bars = newBars
        for index in headers.indices {
            let bar = newBars.indices.contains(index) ? newBars[index] : nil
            headers[index].model = bar?.header
            footers[index].model = bar?.footer
        }
    }

    /// How far right of the area they were laid out for the pages sit: not 0 during a live resize,
    /// when the window is not that area's size.
    private var pagesOffset: CGFloat {
        spread.map { ((bounds.width - $0.arrangement.viewport.width) / 2).rounded(.down) } ?? 0
    }

    private func placePages() {
        guard let spread else { return }
        for index in pages.indices {
            let frame = spread.arrangement.frame(ofPage: index, readsRightToLeft: spread.readsRightToLeft)
                .offsetBy(dx: pagesOffset, dy: 0)
            pages[index].frame = frame
            markViews[index].frame = frame
            headers[index].frame = spread.arrangement.bars.headerFrame(inPage: frame)
            footers[index].frame = spread.arrangement.bars.footerFrame(inPage: frame)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        window.makeFirstResponder(self)
        toolbar?.attach(to: window)
        toolbar?.onCoversPages = { [weak self] covers in self?.toolbarCoversPages(covers) }
        toolbarCoversPages(toolbar?.coversPages == true)
    }

    /// 頁首 and a bookmark's ribbon are where the toolbar lies: they show once it has gone.
    private func toolbarCoversPages(_ covers: Bool) {
        markViews.forEach { $0.toolbarCoversPage(covers) }
        headers.forEach { $0.animator().alphaValue = covers ? 0 : 1 }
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
        guard let colors = spread?.colors ?? emptyBackground else { return }
        colors.background.setFill()
        bounds.fill()
        guard let url = colors.picture else { return }
        if picture?.url != url { picture = (url, NSImage(contentsOf: url)) }
        if let image = picture?.image { ReaderPageBackground.draw(image, in: bounds) }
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
        if let turn {
            onTurn?(turn)
        } else if event.charactersIgnoringModifiers != Self.escape || !putAway() {
            super.keyDown(with: event)
        }
    }

    private static let escape = "\u{1B}"

    /// Esc puts away the selection, or else the search result on the page.
    /// - Returns: false with neither.
    private func putAway() -> Bool {
        guard let reader else { return false }
        if reader.selection != nil {
            reader.selection = nil
        } else if reader.search.isNavigating {
            reader.endSearchStepping()
        } else {
            return false
        }
        return true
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

    /// The pages take no clicks of their own: they reach this view, which tells text from margin.
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    // MARK: - Clicking and selecting

    /// A press on the pages that is still down.
    private struct Press {
        let start: CGPoint
        /// Where in the chapter a selection dragged from here is anchored; nil with no text shown.
        let anchor: Int?
        /// Released where it began it turns the page, or opens the mark under it.
        var isClick: Bool
    }

    private var press: Press?

    /// How far the pointer goes with the button down before it selects: a click that slips a
    /// little still turns the page.
    private static let dragThreshold: CGFloat = 4

    /// Where `event` is in the area the pages were laid out for.
    private func pagePoint(_ event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: point.x - pagesOffset, y: point.y)
    }

    /// The strip the bar lies in is not the pages': a press there moves the window or aims for the
    /// bar. Nor is the press that closes a popover.
    private func isOnPages(_ event: NSEvent) -> Bool {
        toolbar.map { !$0.isInTopBand(event.locationInWindow) && !$0.closesPanel(event) } ?? true
    }

    /// A press puts away what was selected, and that click does no more. With Shift it moves the
    /// selection's nearer end to the pointer; with Control it is a right-click.
    override func mouseDown(with event: NSEvent) {
        press = nil
        guard isOnPages(event) else { return }
        if event.modifierFlags.contains(.control) {
            menu(for: event).map { NSMenu.popUpContextMenu($0, with: event, for: self) }
            return
        }
        let point = pagePoint(event)
        let caret = spread?.caret(nearest: point)
        if event.modifierFlags.contains(.shift), let selected = reader?.selection?.range, let caret {
            let anchor = caret < selected.location + selected.length / 2 ? NSMaxRange(selected) : selected.location
            press = Press(start: point, anchor: anchor, isClick: false)
            select(from: anchor, to: caret)
            return
        }
        press = Press(start: point, anchor: caret, isClick: reader?.selection == nil)
        reader?.selection = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press, let anchor = press.anchor else { return }
        let point = pagePoint(event)
        guard !press.isClick || hypot(point.x - press.start.x, point.y - press.start.y) >= Self.dragThreshold,
              let caret = spread?.caret(nearest: point) else { return }
        // Moved, and still between the same two characters: not a selection yet.
        guard !press.isClick || caret != anchor else { return }
        self.press?.isClick = false
        select(from: anchor, to: caret)
    }

    /// A press that moved the window reaches the pages as its release alone.
    override func mouseUp(with event: NSEvent) {
        defer { press = nil }
        guard let press, press.isClick, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        let point = pagePoint(event)
        if let note = note(at: point) {
            reader?.showNote(on: note)
        } else if let highlight = highlight(at: point) {
            reader?.selection = highlight.textRange
            NSMenu.popUpContextMenu(selectionMenu(), with: event, for: self)
        } else {
            onTurn?(convert(event.locationInWindow, from: nil).x < bounds.midX ? .left : .right)
        }
    }

    private func select(from anchor: Int, to caret: Int) {
        guard let chapter = spread?.chapter else { return }
        let range = NSRange(location: min(anchor, caret), length: abs(anchor - caret))
        reader?.selection = range.length > 0 ? MacReaderTextRange(spineIndex: chapter.spineIndex, range: range) : nil
    }

    /// The highlight whose note badge is at `point`.
    private func note(at point: CGPoint) -> Bookmark? {
        let point = CGPoint(x: point.x + pagesOffset, y: point.y)
        let id = markViews.lazy.filter { !$0.isHidden }.compactMap { $0.note(at: $0.convert(point, from: self)) }.first
        return id.flatMap { id in reader?.marks?.highlights.first { $0.id == id } }
    }

    /// The highlight or underline drawn over the text at `point`.
    private func highlight(at point: CGPoint) -> Bookmark? {
        guard let spread, let chapter = spread.chapter, let character = spread.character(at: point) else { return nil }
        return reader?.marks?.annotation(covering: MacReaderTextRange(spineIndex: chapter.spineIndex, range: character))
    }

    // MARK: - The menu on the text

    /// The right-click menu acts on what is selected. Off the selection it takes the highlight
    /// under the pointer, or the word.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard isOnPages(event), let reader, let spread, let chapter = spread.chapter else { return nil }
        let point = pagePoint(event)
        if let selection = reader.selection, spread.rects(of: selection.range).contains(where: { $0.contains(point) }) {
            return selectionMenu()
        }
        guard let character = spread.character(at: point) else { return nil }
        reader.selection = highlight(at: point)?.textRange
            ?? MacReaderTextRange(spineIndex: chapter.spineIndex, range: chapter.word(at: character.location))
        return selectionMenu()
    }

    private static let highlightColors: [(color: AnnotationColor, title: String)] = [
        (.yellow, "黃色"), (.green, "綠色"), (.blue, "藍色"), (.pink, "粉色"), (.orange, "橙色"),
    ]

    /// What the reader can do with the selection, under the iOS selection menu's names.
    private func selectionMenu() -> NSMenu {
        let menu = NSMenu()
        guard let reader else { return menu }
        let annotation = reader.selectedAnnotation
        if reader.marks != nil {
            let highlights = NSMenu()
            for (color, title) in Self.highlightColors {
                let item = MacActionMenuItem(localized(title)) { reader.annotateSelection(style: .highlight, color: color) }
                item.showImage(NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(paletteColors: [color.uiColor])))
                item.state = annotation?.annotationStyle == .highlight && annotation?.annotationColor == color ? .on : .off
                highlights.addItem(item)
            }
            highlights.addItem(.separator())
            let underline = MacActionMenuItem(localized("下劃線")) { reader.annotateSelection(style: .underline, color: .yellow) }
            underline.state = annotation?.annotationStyle == .underline ? .on : .off
            highlights.addItem(underline)
            let submenu = NSMenuItem(title: localized("重點"), action: nil, keyEquivalent: "")
            submenu.submenu = highlights
            menu.addItem(submenu)
            let note = MacActionMenuItem(localized("筆記")) { reader.writeNoteOnSelection() }
            if !reader.allowsNoteEditing {
                note.showImage(NSImage(systemSymbolName: "lock.fill", accessibilityDescription: localized("需要 Pro")))
                note.setAccessibilityLabel("\(note.title), \(localized("需要 Pro"))")
            }
            menu.addItem(note)
            menu.addItem(.separator())
        }
        menu.addItem(MacActionMenuItem(localized("複製")) { reader.copySelection() })
        if reader.dictionaryTerm != nil {
            menu.addItem(MacActionMenuItem(localized("查字典")) { [weak self] in self?.lookUpSelection() })
        }
        menu.addItem(MacActionMenuItem(localized("搜尋書籍")) {
            guard let text = reader.selectedText else { return }
            reader.runSearch(text)
            reader.openPanel = .search
        })
        if let annotation {
            menu.addItem(.separator())
            menu.addItem(MacActionMenuItem(localized("刪除標註")) {
                reader.selection = nil
                reader.delete(annotation)
            })
        }
        return menu
    }

    /// The system dictionary on the selection, beside it.
    private func lookUpSelection() {
        guard let reader, let term = reader.dictionaryTerm, let selection = reader.selection,
              let line = spread?.rects(of: selection.range).first else { return }
        showDefinition(for: NSAttributedString(string: term), at: CGPoint(x: line.minX + pagesOffset, y: line.maxY))
    }

    /// 編輯 › 拷貝.
    @objc func copy(_ sender: Any?) { reader?.copySelection() }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        menuItem.action != #selector(copy(_:)) || reader?.selection != nil
    }

    // MARK: - The pointer and the toolbar

    override func mouseEntered(with event: NSEvent) { pointerMoved(event) }
    override func mouseMoved(with event: NSEvent) { pointerMoved(event) }
    override func mouseExited(with event: NSEvent) {
        toolbar?.pointerLeft()
        NSCursor.arrow.set()
    }

    /// Over text the pointer is the text cursor, lying down in vertical text.
    private func pointerMoved(_ event: NSEvent) {
        toolbar?.pointerMoved(to: event.locationInWindow)
        let isOverText = toolbar?.isInTopBand(event.locationInWindow) != true && spread?.character(at: pagePoint(event)) != nil
        let textCursor: NSCursor = markViews[0].isVertical ? .iBeamCursorForVerticalLayout : .iBeam
        (isOverText ? textCursor : .arrow).set()
    }

    // MARK: - VoiceOver

    /// The pages in reading order, each followed by its page number: in a book that reads right to
    /// left the first page is the one on the right.
    override func accessibilityChildren() -> [Any]? {
        zip(pages, footers).flatMap { [$0, $1] as [NSView] }.filter { !$0.isHidden && $0.alphaValue > 0 }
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
    /// The reader's own picture is behind the page: the book's page colour does not cover it.
    private var hasPicture = false
    private var margin: CGFloat = 0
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
        hasPicture = spread.colors.picture != nil
        margin = spread.arrangement.contentInsets.left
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
            ReaderDisplayListDrawer.draw(list, in: context, skipAuthoredBackgroundPaint: hasPicture)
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
        let width = max(0, bounds.width - 2 * margin)
        let height = lines.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                        options: [.usesLineFragmentOrigin, .usesFontLeading]).height
        lines.draw(with: CGRect(x: margin, y: (bounds.height - height) / 2, width: width, height: height),
                   options: [.usesLineFragmentOrigin, .usesFontLeading])
    }
}

/// 頁首 or 頁尾 of a page, drawn as the iOS reader draws them (`ReaderBarRenderer`). VoiceOver reads
/// what 頁尾 says with the names of its parts; 頁首 names the chapter the page's text is from.
final class MacReaderBarView: NSView {
    var model: ReaderBarRenderModel? {
        didSet {
            guard model != oldValue else { return }
            isHidden = model == nil
            setAccessibilityValue(model?.accessibilityValue)
            needsDisplay = true
        }
    }

    override var isFlipped: Bool { true }

    init(_ name: String) {
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(name)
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

/// A menu item that runs what it was made with.
private final class MacActionMenuItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(runItem(_:)), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Puts `image` before the title. From macOS 27 a menu leaves symbols out unless the item asks.
    func showImage(_ image: NSImage?) {
        self.image = image
        if #available(macOS 27, *) { preferredImageVisibility = .visible }
    }

    @objc private func runItem(_ sender: Any?) { run() }
}

/// The pages in SwiftUI.
struct MacReaderSurface: NSViewRepresentable {
    let reader: MacReaderSession
    let spread: MacReaderSpread?
    let marks: MacReaderPageMarks
    let bars: [ReaderPageBars?]
    let emptyBackground: MacReaderSpread.Colors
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
        view.emptyBackground = emptyBackground
        view.toolbar = toolbar
        view.reader = reader
        view.onSizeSettled = onSizeSettled
        view.onTurn = onTurn
        view.onEnlargeText = onEnlargeText
        view.show(spread, marks: marks)
        view.show(bars)
    }
}
