import AppKit
import YueduCoreText

/// A book's text on screen as the pointer and the keys use it, whether it is turned by the page
/// (`MacReaderSurfaceView`) or scrolls (`MacReaderStripView`): selecting, the menu on the text, marks,
/// links, and the toolbar that comes and goes with the pointer.
///
/// It is the window's first responder, so the keys work whatever was clicked last in the toolbar;
/// what draws the text lies in it and takes no clicks.
class MacReaderTextView: NSView, NSMenuItemValidation {
    var onTurn: ((MacPageTurn) -> Void)?
    var onEnlargeText: (() -> Void)?
    /// The open book, whose text is selected and marked here.
    weak var reader: MacReaderSession? {
        didSet { reader?.textView = self }
    }
    /// The bar over the top of the text, shown and hidden by where the pointer is.
    weak var toolbar: MacReaderToolbar?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: - What each way of reading shows

    /// The text on screen.
    var textAreas: [MacReaderTextArea] { [] }
    /// Where the areas' space starts in this view.
    var areasOrigin: CGPoint { .zero }
    var textIsVertical: Bool { false }
    /// The highlight whose note badge is at `point` of this view.
    func note(at point: CGPoint) -> UUID? { nil }
    /// A click on neither a mark nor a link.
    func clicked(at point: CGPoint) {}

    /// Where `text` is on screen, in this view.
    func rects(of text: MacReaderTextRange) -> [CGRect] {
        textAreas.rects(of: text).map { $0.offsetBy(dx: areasOrigin.x, dy: areasOrigin.y) }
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
    /// A video or a web page playing over them takes its own.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return liveViews.holds(hit) ? hit : self
    }

    // MARK: - Videos and web pages

    private lazy var liveViews = MacReaderLiveViews(in: self)

    /// Puts what plays in the text where it is on screen now.
    func placeLiveViews() {
        liveViews.reconcile(textAreas.media.compactMap { item in
            InlineLiveContent(media: item.media).map { ($0, item.frame.offsetBy(dx: areasOrigin.x, dy: areasOrigin.y)) }
        })
    }

    /// A video and a web page start in their place; a sound opens its player.
    private func start(_ media: EPUBMediaAttachment, at frame: CGRect) {
        if let content = InlineLiveContent(media: media) {
            liveViews.start(content, frame: frame.offsetBy(dx: areasOrigin.x, dy: areasOrigin.y))
        } else {
            reader?.bookSheet = .sound(media)
        }
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        textAreas.media.map { item in
            let name = InlineLiveContent(media: item.media)?.accessibilityActionName ?? EPUBMediaPlayerView.playActionName(item.media)
            return NSAccessibilityCustomAction(name: name) { [weak self] in
                self?.start(item.media, at: item.frame)
                return self != nil
            }
        }
    }

    // MARK: - Clicking and selecting

    /// A press on the pages that is still down.
    private struct Press {
        let start: CGPoint
        /// Where in the chapter a selection dragged from here is anchored; nil with no text shown.
        let anchor: CoreTextReadingPosition?
        /// Released where it began it turns the page, or opens the mark under it.
        var isClick: Bool
    }

    private var press: Press?

    /// How far the pointer goes with the button down before it selects: a click that slips a
    /// little still turns the page.
    private static let dragThreshold: CGFloat = 4

    /// Where `event` is in the space of `textAreas`.
    private func pagePoint(_ event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: point.x - areasOrigin.x, y: point.y - areasOrigin.y)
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
        let caret = textAreas.caret(nearest: point)
        if event.modifierFlags.contains(.shift), let selection = reader?.selection,
           let caret = textAreas.caret(nearest: point, in: selection.spineIndex) {
            let selected = selection.range
            let anchor = CoreTextReadingPosition(
                spineIndex: selection.spineIndex,
                charOffset: caret.charOffset < selected.location + selected.length / 2 ? NSMaxRange(selected) : selected.location)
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
              let caret = textAreas.caret(nearest: point, in: anchor.spineIndex) else { return }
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
        let here = convert(event.locationInWindow, from: nil)
        if let id = note(at: here), let note = reader?.marks?.highlights.first(where: { $0.id == id }) {
            reader?.showNote(on: note)
        } else if let link = textAreas.link(at: point) {
            reader?.follow(link, from: CGRect(origin: here, size: .zero).insetBy(dx: -DSSpacing.xs, dy: -DSSpacing.xs))
        } else if let highlight = highlight(at: point) {
            reader?.selection = highlight.textRange
            NSMenu.popUpContextMenu(selectionMenu(), with: event, for: self)
        } else if let playing = textAreas.media.first(where: { $0.frame.contains(point) }) {
            start(playing.media, at: playing.frame)
        } else if let picture = textAreas.picture(at: point), let image = picture.image {
            reader?.picture = MacReaderPicture(image: image, name: picture.alt)
        } else {
            clicked(at: here)
        }
    }

    private func select(from anchor: CoreTextReadingPosition, to caret: CoreTextReadingPosition) {
        let range = NSRange(location: min(anchor.charOffset, caret.charOffset), length: abs(anchor.charOffset - caret.charOffset))
        reader?.selection = range.length > 0 ? MacReaderTextRange(spineIndex: anchor.spineIndex, range: range) : nil
    }

    /// The highlight or underline drawn over the text at `point`.
    private func highlight(at point: CGPoint) -> Bookmark? {
        textAreas.character(at: point).flatMap { reader?.marks?.annotation(covering: $0) }
    }

    // MARK: - The menu on the text

    /// The right-click menu acts on what is selected. Off the selection it takes the highlight
    /// under the pointer, or the word.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard isOnPages(event), let reader else { return nil }
        let point = pagePoint(event)
        if let selection = reader.selection, textAreas.rects(of: selection).contains(where: { $0.contains(point) }) {
            return selectionMenu()
        }
        if textAreas.link(at: point) == nil, let picture = textAreas.picture(at: point)?.image {
            return pictureMenu(picture)
        }
        guard let word = textAreas.word(at: point) else { return nil }
        reader.selection = highlight(at: point)?.textRange ?? word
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
            if !DictionaryRuleStore.shared.enabledRules.isEmpty {
                menu.addItem(MacActionMenuItem(localized("字典規則")) { reader.lookUpInDictionaries() })
            }
        }
        menu.addItem(MacActionMenuItem(localized("翻譯")) { reader.translationText = reader.selectedText })
        let actions = reader.selectionActions
        if !actions.isEmpty {
            menu.addItem(.separator())
            for action in actions { menu.addItem(MacActionMenuItem(action.title) { reader.ask(action) }) }
            menu.addItem(.separator())
        }
        if reader.record != nil { menu.addItem(MacActionMenuItem(localized("替換")) { reader.replaceSelection() }) }
        menu.addItem(MacActionMenuItem(localized("搜尋書籍")) {
            guard let text = reader.selectedText else { return }
            reader.runSearch(text)
            reader.openPanel = .search
        })
        if let narrator = reader.narrator, let selection = reader.selection {
            menu.addItem(MacActionMenuItem(localized("Mac.ReadFromHere")) {
                reader.selection = nil
                narrator.read(selection.start)
            })
        }
        if let annotation {
            menu.addItem(.separator())
            menu.addItem(MacActionMenuItem(localized("刪除標註")) {
                reader.selection = nil
                reader.delete(annotation)
            })
        }
        return menu
    }

    /// What the reader can do with a picture of the book.
    private func pictureMenu(_ picture: NSImage) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(MacActionMenuItem(localized("複製")) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([picture])
        })
        return menu
    }

    /// The system dictionary on the selection, beside it.
    private func lookUpSelection() {
        guard let reader, let term = reader.dictionaryTerm, let selection = reader.selection,
              let line = textAreas.rects(of: selection).first else { return }
        showDefinition(for: NSAttributedString(string: term), at: CGPoint(x: line.minX + areasOrigin.x, y: line.maxY + areasOrigin.y))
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
        guard toolbar?.isInTopBand(event.locationInWindow) != true else { return NSCursor.arrow.set() }
        let areas = textAreas, point = pagePoint(event)
        if areas.link(at: point) != nil {
            NSCursor.pointingHand.set()
        } else if areas.character(at: point) != nil {
            (textIsVertical ? NSCursor.iBeamCursorForVerticalLayout : .iBeam).set()
        } else {
            NSCursor.arrow.set()
        }
    }
}

/// A menu item that runs what it was made with.
final class MacActionMenuItem: NSMenuItem {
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
