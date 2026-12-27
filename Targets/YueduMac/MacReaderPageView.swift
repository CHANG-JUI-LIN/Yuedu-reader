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
final class MacReaderSurfaceView: MacReaderTextView {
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
    override var onTurn: ((MacPageTurn) -> Void)? {
        didSet { for page in pages { page.onTurn = onTurn } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        for view in pages + markViews + headers + footers {
            view.isHidden = true
            addSubview(view)
        }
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
        placeLiveViews()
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
        placeLiveViews()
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

    override var textAreas: [MacReaderTextArea] { spread?.textAreas ?? [] }
    override var areasOrigin: CGPoint { CGPoint(x: pagesOffset, y: 0) }
    override var textIsVertical: Bool { markViews[0].isVertical }

    override func note(at point: CGPoint) -> UUID? {
        markViews.lazy.filter { !$0.isHidden }.compactMap { $0.note(at: $0.convert(point, from: self)) }.first
    }

    /// A click on neither a mark nor a link turns the page.
    override func clicked(at point: CGPoint) { onTurn?(point.x < bounds.midX ? .left : .right) }

    private var swipe = MacSwipeTurn()

    /// Two fingers sideways turn the page, as if it were pushed.
    override func scrollWheel(with event: NSEvent) {
        guard let turn = swipe.turn(for: event) else { return }
        onTurn?(turn == .next ? .right : .left)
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
