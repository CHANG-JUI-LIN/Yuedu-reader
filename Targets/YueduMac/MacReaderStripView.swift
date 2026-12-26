import AppKit
import SwiftUI
import YueduCoreText

/// A book that scrolls (捲動): its chapters one after another in a scroll view between 頁首 and 頁尾,
/// drawn a window's height at a time from the browser engine's text (`MacReaderStrip`).
///
/// The scroll view shows and scrolls; the clicks and the keys are this view's, as with pages
/// (`MacReaderTextView`), so the text is selected and marked the same way.
final class MacReaderStripView: MacReaderTextView {
    private(set) var strip: MacReaderStrip?
    private var marks = MacReaderStripMarks()
    private var colors: MacReaderSpread.Colors?
    private let scrollView = NSScrollView()
    private let document = MacStripDocumentView()
    private var tiles: [MacStripTile.ID: MacStripTile] = [:]
    private var notices: [Int: NSView] = [:]
    private let header = MacReaderBarView(localized("頁眉"))
    private let footer = MacReaderBarView(localized("閱讀進度"))
    /// The page's colour under the toolbar while it is up, so its buttons are not drawn over text.
    private let toolbarBand = NSView()
    private var picture: (url: URL, image: NSImage?)?
    /// The strip moves the scroll view, not the reader.
    private var isPlacing = false
    private var autoScroll: CADisplayLink?
    private var areas: [MacReaderTextArea]?

    var onSizeSettled: ((CGSize) -> Void)?
    /// The reader scrolled: far enough for a new place, or to a stop.
    var onScroll: ((_ stopped: Bool) -> Void)?
    var onAutoScroll: ((Bool) -> Void)?
    /// The screen a chapter that did not load, or is on its way, stands on.
    var notice: ((Int, MacReaderStrip.Content) -> NSView)?
    private var reportedTop: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.documentView = document
        scrollView.contentView.postsBoundsChangedNotifications = true
        toolbarBand.wantsLayer = true
        toolbarBand.alphaValue = 0
        for view in [scrollView, header, footer, toolbarBand] { addSubview(view) }
        header.isHidden = true
        footer.isHidden = true
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(boundsChanged), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        center.addObserver(self, selector: #selector(scrollStopped), name: NSScrollView.didEndLiveScrollNotification, object: scrollView)
        document.setAccessibilityElement(false)
    }

    // MARK: - Showing

    func show(_ newStrip: MacReaderStrip, marks newMarks: MacReaderStripMarks, colors newColors: MacReaderSpread.Colors) {
        if newStrip !== strip {
            strip?.onChange = nil
            strip = newStrip
            tiles.values.forEach { $0.removeFromSuperview() }
            tiles = [:]
            notices.values.forEach { $0.removeFromSuperview() }
            notices = [:]
            newStrip.onChange = { [weak self] in self?.stripChanged() }
            let isVertical = newStrip.arrangement.isVertical
            scrollView.hasVerticalScroller = !isVertical
            scrollView.hasHorizontalScroller = isVertical
            needsLayout = true
            stripChanged()
        }
        if colors != newColors {
            colors = newColors
            needsDisplay = true
            toolbarBand.layer?.backgroundColor = newColors.background.withAlphaComponent(0.94).cgColor
        }
        guard marks != newMarks else { return }
        marks = newMarks
        for tile in tiles.values { tile.show(marks) }
    }

    func show(_ bars: ReaderPageBars?) {
        header.model = bars?.header
        footer.model = bars?.footer
    }

    override func layout() {
        super.layout()
        placeViews()
    }

    private func placeViews() {
        guard let arrangement = strip?.arrangement else { return }
        // During a live resize the text keeps its width, in the middle of the window.
        var frame = arrangement.frame
        frame.size.height = max(1, frame.height + bounds.height - arrangement.viewport.height)
        frame.origin.x = arrangement.isVertical ? 0 : ((bounds.width - arrangement.viewport.width) / 2).rounded(.down)
        if arrangement.isVertical { frame.size.width = bounds.width }
        scrollView.frame = frame
        header.frame = arrangement.bars.headerFrame(inPage: bounds)
        footer.frame = arrangement.bars.footerFrame(inPage: bounds)
        toolbarBand.frame = CGRect(x: 0, y: 0, width: bounds.width, height: MacPageArrangement.toolbarHeight)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        placeViews()
        if !inLiveResize { onSizeSettled?(newSize) }
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        onSizeSettled?(bounds.size)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return stopAutoScroll() }
        window.makeFirstResponder(self)
        toolbar?.attach(to: window)
        toolbar?.onCoversPages = { [weak self] covers in self?.toolbarCoversText(covers) }
        toolbarCoversText(toolbar?.coversPages == true)
    }

    private func toolbarCoversText(_ covers: Bool) {
        toolbarBand.animator().alphaValue = covers ? 1 : 0
        header.animator().alphaValue = covers ? 0 : 1
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let colors else { return }
        colors.background.setFill()
        bounds.fill()
        guard let url = colors.picture else { return }
        if picture?.url != url { picture = (url, NSImage(contentsOf: url)) }
        if let image = picture?.image { ReaderPageBackground.draw(image, in: bounds) }
    }

    /// The scrollers are the reader's to drag, and so are a failed chapter's buttons; the rest is
    /// this view's.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if hit is NSScroller || notices.values.contains(where: { hit.isDescendant(of: $0) }) { return hit }
        return self
    }

    // MARK: - The strip in the scroll view

    /// Where a stretch of the strip is in the document view.
    private func rect(from start: CGFloat, length: CGFloat) -> CGRect {
        guard let strip else { return .zero }
        let insets = strip.arrangement.insets
        return strip.arrangement.isVertical
            ? CGRect(x: strip.length - start - length, y: insets.top, width: length, height: strip.arrangement.contentSize.height)
            : CGRect(x: insets.left, y: start, width: strip.arrangement.contentSize.width, height: length)
    }

    private func stripChanged() {
        guard let strip else { return }
        isPlacing = true
        let arrangement = strip.arrangement
        document.setFrameSize(arrangement.isVertical ? CGSize(width: strip.length, height: arrangement.viewport.height)
            : CGSize(width: arrangement.viewport.width, height: strip.length))
        scrollView.contentView.setBoundsOrigin(origin(for: strip.top))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        isPlacing = false
        placeTiles()
        report(stopped: true)
    }

    private func origin(for top: CGFloat) -> CGPoint {
        guard let strip else { return .zero }
        return strip.arrangement.isVertical ? CGPoint(x: strip.length - top - scrollView.contentView.bounds.width, y: 0)
            : CGPoint(x: 0, y: top)
    }

    @objc private func boundsChanged() {
        guard !isPlacing, let strip else { return }
        let bounds = scrollView.contentView.bounds
        strip.scrolled(to: strip.arrangement.isVertical ? strip.length - bounds.maxX : bounds.minY)
        placeTiles()
        if abs(strip.top - reportedTop) >= strip.arrangement.length / 4 { report(stopped: false) }
    }

    @objc private func scrollStopped() { report(stopped: true) }

    private func report(stopped: Bool) {
        guard let strip else { return }
        reportedTop = strip.top
        onScroll?(stopped)
    }

    /// Makes a view for each window's height of text near the one shown, and lets the others go.
    private func placeTiles() {
        guard let strip else { return }
        areas = nil
        let length = strip.arrangement.length
        let from = strip.top - length / 2, to = strip.top + 1.5 * length
        var wanted: Set<MacStripTile.ID> = []
        var waiting: Set<Int> = []
        for entry in strip.entries(from: from, to: to) {
            guard let chapter = entry.chapter else {
                waiting.insert(entry.spine)
                let view = notices[entry.spine] ?? notice?(entry.spine, entry.content)
                guard let view else { continue }
                if view.superview == nil { document.addSubview(view) }
                notices[entry.spine] = view
                view.frame = rect(from: entry.start, length: entry.length)
                continue
            }
            let first = max(0, Int((from - entry.start) / length)), last = Int((min(to, entry.start + entry.length) - entry.start) / length)
            for index in first...max(first, last) {
                let start = CGFloat(index) * length
                guard start < entry.length else { break }
                let id = MacStripTile.ID(spine: entry.spine, index: index)
                wanted.insert(id)
                let tileLength = min(length, entry.length - start)
                let tile = tiles[id] ?? MacStripTile()
                if tiles[id] == nil {
                    tiles[id] = tile
                    document.addSubview(tile)
                }
                tile.frame = rect(from: entry.start + start, length: tileLength)
                let source = strip.arrangement.isVertical
                    ? CGRect(x: chapter.document.contentWidth - start - tileLength, y: 0, width: tileLength, height: tile.frame.height)
                    : CGRect(x: 0, y: start, width: tile.frame.width, height: tileLength)
                tile.show(chapter, rect: source, ink: strip.settings.textColor)
                tile.show(marks)
            }
        }
        for (id, tile) in tiles where !wanted.contains(id) {
            tile.removeFromSuperview()
            tiles[id] = nil
        }
        for (spine, view) in notices where !waiting.contains(spine) {
            view.removeFromSuperview()
            notices[spine] = nil
        }
        document.show(strip.entries(from: from, to: to).compactMap { entry in
            guard let chapter = entry.chapter, let background = chapter.pageBackground else { return nil }
            var band = rect(from: entry.start, length: entry.length)
            if strip.arrangement.isVertical { (band.origin.y, band.size.height) = (0, document.frame.height) }
            else { (band.origin.x, band.size.width) = (0, document.frame.width) }
            return .init(frame: band, background: background, image: chapter.pageBackgroundImage, page: strip.arrangement.frame.size)
        })
        placeLiveViews()
    }

    // MARK: - The text on screen

    override var textAreas: [MacReaderTextArea] {
        if let areas { return areas }
        guard let strip else { return [] }
        let made: [MacReaderTextArea] = strip.entries(from: strip.top, to: strip.top + strip.arrangement.length).compactMap { entry in
            guard let chapter = entry.chapter else { return nil }
            let from = max(0, strip.top - entry.start), to = min(entry.length, strip.top + strip.arrangement.length - entry.start)
            guard from < to else { return nil }
            let shown = strip.arrangement.isVertical
                ? CGRect(x: chapter.document.contentWidth - to, y: 0, width: to - from, height: strip.arrangement.contentSize.height)
                : CGRect(x: 0, y: from, width: strip.arrangement.contentSize.width, height: to - from)
            let list = chapter.document.items(in: shown)
            return MacReaderTextArea(
                list: list, frame: convert(rect(from: entry.start + from, length: to - from), from: document),
                chapter: MacReaderChapterText(spineIndex: entry.spine, text: chapter.document.sourceText as NSString, paragraphs: chapter.paragraphRanges),
                links: .build(from: list, spineIndex: entry.spine, anchors: chapter.document.linkAnchors),
                media: chapter.mediaAttachments)
        }
        areas = made
        return made
    }

    override var textIsVertical: Bool { strip?.arrangement.isVertical == true }

    override func note(at point: CGPoint) -> UUID? {
        tiles.values.lazy.compactMap { $0.note(at: $0.convert(point, from: self)) }.first
    }

    // MARK: - Scrolling

    override func scrollWheel(with event: NSEvent) {
        stopAutoScroll()
        if event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 { toolbar?.pageTurned() }
        // A plain wheel has one axis, which scrolls vertical text too.
        if textIsVertical, !event.hasPreciseScrollingDeltas, event.scrollingDeltaX == 0, let strip {
            move(to: min(max(0, strip.top - event.scrollingDeltaY * 40), strip.furthestTop), animated: false)
            report(stopped: true)
            return
        }
        scrollView.scrollWheel(with: event)
        if !event.hasPreciseScrollingDeltas { report(stopped: true) }
    }

    override func keyDown(with event: NSEvent) {
        let step: CGFloat? = switch event.specialKey {
        case .downArrow: 1
        case .upArrow: -1
        default: nil
        }
        guard let step, let strip, !textIsVertical else { return super.keyDown(with: event) }
        move(to: min(max(0, strip.top + step * 60), strip.furthestTop), animated: !event.isARepeat)
    }

    /// Scrolls a screen on (1) or back (-1).
    /// - Returns: false at the end of what is laid out.
    func turn(by screens: Int) -> Bool {
        stopAutoScroll()
        guard let target = strip?.target(by: CGFloat(screens)) else { return false }
        move(to: target, animated: true)
        return true
    }

    /// Brings `place` to the reading line, when it is near.
    /// - Returns: false when it is not: the strip opens there instead.
    func scroll(to place: CoreTextReadingPosition) -> Bool {
        guard let strip, let target = strip.top(showing: place),
              abs(target - strip.top) < 2 * strip.arrangement.length else { return false }
        move(to: target, animated: true)
        return true
    }

    private func move(to target: CGFloat, animated: Bool) {
        guard let strip, !strip.isAnimating else { return }
        let clip = scrollView.contentView
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            clip.scroll(to: origin(for: target))
            scrollView.reflectScrolledClipView(clip)
            return report(stopped: true)
        }
        strip.isAnimating = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            clip.animator().setBoundsOrigin(origin(for: target))
        } completionHandler: { [weak self, weak strip] in
            MainActor.assumeIsolated {
                strip?.isAnimating = false
                self?.report(stopped: true)
            }
        }
    }

    // MARK: - 自動捲動

    func toggleAutoScroll() {
        if autoScroll != nil { return stopAutoScroll() }
        let link = displayLink(target: self, selector: #selector(autoScrollTick))
        link.add(to: .main, forMode: .common)
        autoScroll = link
        toolbar?.pageTurned()
        onAutoScroll?(true)
    }

    func stopAutoScroll() {
        guard let autoScroll else { return }
        autoScroll.invalidate()
        self.autoScroll = nil
        onAutoScroll?(false)
        report(stopped: true)
    }

    @objc private func autoScrollTick(_ link: CADisplayLink) {
        guard let strip else { return }
        guard strip.top < strip.furthestTop else { return stopAutoScroll() }
        let speed = strip.arrangement.length / MacReaderAutoScroll.secondsPerScreen
        // The clip view keeps whole pixels, the strip the exact distance.
        let target = min(strip.top + speed * (link.targetTimestamp - link.timestamp), strip.furthestTop)
        isPlacing = true
        scrollView.contentView.setBoundsOrigin(origin(for: target))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        isPlacing = false
        strip.scrolled(to: target)
        placeTiles()
        if abs(strip.top - reportedTop) >= strip.arrangement.length / 4 { report(stopped: false) }
    }

    // MARK: - VoiceOver

    override func accessibilityChildren() -> [Any]? {
        tiles.sorted { ($0.key.spine, $0.key.index) < ($1.key.spine, $1.key.index) }.map { $0.value as NSView }
            + Array(notices.values) + [footer].filter { !$0.isHidden }
    }
}

/// What is marked in a scrolling book.
struct MacReaderStripMarks: Equatable {
    var selection: MacReaderTextRange?
    var searchHit: MacReaderTextRange?
    var annotations: [CoreTextTextAnnotation] = []
    var spoken: MacReaderTextRange?
    var spokenStyle: ReaderPlaybackHighlightStyle?

    func inChapter(_ spine: Int) -> MacReaderPageMarks {
        MacReaderPageMarks(selection: selection?.spineIndex == spine ? selection?.range : nil,
                           searchHit: searchHit?.spineIndex == spine ? searchHit?.range : nil,
                           spoken: spoken?.spineIndex == spine ? spoken?.range : nil, spokenStyle: spokenStyle,
                           annotations: annotations.filter { $0.spineIndex == spine })
    }
}

/// The strip's whole length, with the books' own page backgrounds behind their chapters.
private final class MacStripDocumentView: NSView {
    struct Band {
        let frame: CGRect
        let background: BrowserPageBackground
        let image: NSImage?
        let page: CGSize
    }

    private var bands: [Band] = []

    override var isFlipped: Bool { true }

    func show(_ newBands: [Band]) {
        guard newBands.map(\.frame) != bands.map(\.frame) || newBands.map(\.background) != bands.map(\.background) else { return }
        bands = newBands
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        for band in bands where band.frame.intersects(dirtyRect) {
            if let color = band.background.color {
                color.setFill()
                band.frame.intersection(dirtyRect).fill()
            }
            guard let image = band.image, band.page.height > 0,
                  let tiling = band.background.imageTiling(for: image.size, onPageOf: band.page) else { continue }
            NSGraphicsContext.saveGraphicsState()
            band.frame.clip()
            let first = Int((max(dirtyRect.minY, band.frame.minY) - band.frame.minY) / band.page.height)
            let last = Int((min(dirtyRect.maxY, band.frame.maxY) - band.frame.minY) / band.page.height)
            for page in first...max(first, last) {
                for tile in tiling.offsetBy(dx: band.frame.minX, dy: band.frame.minY + CGFloat(page) * band.page.height).tiles() {
                    image.draw(in: tile, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                }
            }
            NSGraphicsContext.restoreGraphicsState()
        }
    }
}

/// A window's height of one chapter, with its marks. VoiceOver reads it as text.
private final class MacStripTile: NSView {
    struct ID: Hashable {
        let spine: Int
        let index: Int
    }

    private var chapter: BrowserScrollChapter?
    private var source: CGRect = .zero
    private var revision: UInt64 = 0
    private var list = DisplayList(items: [])
    private var range: ReaderPageBookmarkRange?
    private var ink: NSColor = .textColor
    private var marks: MacReaderPageMarks?
    private let marksView = MacReaderMarksView()

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        marksView.frame = bounds
        marksView.autoresizingMask = [.width, .height]
        addSubview(marksView)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows `rect` of `chapter`, drawn again only when what is in it changed.
    func show(_ chapter: BrowserScrollChapter, rect: CGRect, ink: NSColor) {
        guard chapter !== self.chapter || rect != source || chapter.layoutRevision != revision || ink != self.ink else { return }
        let new = chapter.document.items(in: rect)
        let isSame = chapter === self.chapter && rect == source && ink == self.ink && new.hasSameContents(as: list)
        (self.chapter, source, revision, self.ink) = (chapter, rect, chapter.layoutRevision, ink)
        guard !isSame else { return }
        list = new
        let ranges: [NSRange] = new.items.compactMap { item in
            if case .text(let text) = item, text.sourceRange.length > 0 { text.sourceRange } else { nil }
        }
        let text = chapter.document.sourceText as NSString
        let start = ranges.map(\.location).min() ?? 0, end = min(ranges.map(NSMaxRange).max() ?? 0, text.length)
        range = ReaderPageBookmarkRange(spineIndex: chapter.spineIndex, startOffset: start, endOffset: end)
        setAccessibilityValue(start < end ? text.substring(with: NSRange(location: start, length: end - start)) : "")
        needsDisplay = true
        marks = nil
    }

    func show(_ all: MacReaderStripMarks) {
        guard let range else { return }
        let new = all.inChapter(range.spineIndex)
        guard new != marks else { return }
        marks = new
        marksView.show(new, on: list, range: range, ink: ink)
    }

    func note(at point: CGPoint) -> UUID? { marksView.note(at: point) }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        ReaderDisplayListDrawer.draw(list, in: context, skipAuthoredBackgroundPaint: chapter?.usesReaderBackground == true)
    }
}

/// The scrolling book in SwiftUI.
struct MacReaderStripSurface: NSViewRepresentable {
    let reader: MacReaderSession
    let strip: MacReaderStrip
    let marks: MacReaderStripMarks
    let bars: ReaderPageBars?
    let colors: MacReaderSpread.Colors
    var onSizeSettled: (CGSize) -> Void = { _ in }
    var onTurn: (MacPageTurn) -> Void = { _ in }
    var onEnlargeText: () -> Void = {}

    func makeNSView(context: Context) -> MacReaderStripView {
        let view = MacReaderStripView(frame: .zero)
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: MacReaderStripView, context: Context) {
        view.toolbar = reader.toolbar
        view.reader = reader
        view.onSizeSettled = onSizeSettled
        view.onTurn = onTurn
        view.onEnlargeText = onEnlargeText
        view.onScroll = { [weak reader] stopped in reader?.scrolled(stopped: stopped) }
        view.onAutoScroll = { [weak reader] in reader?.isAutoScrolling = $0 }
        view.notice = { [reader, colors] spine, content in
            NSHostingView(rootView: MacStripNotice(reader: reader, spine: spine, hasFailed: { if case .failed = content { true } else { false } }(),
                                                   colors: colors))
        }
        view.show(strip, marks: marks, colors: colors)
        view.show(bars)
    }

    static func dismantleNSView(_ view: MacReaderStripView, coordinator: ()) { view.stopAutoScroll() }
}

/// What stands in the place of a chapter without its text: on its way, or why it did not come.
private struct MacStripNotice: View {
    let reader: MacReaderSession
    let spine: Int
    let hasFailed: Bool
    let colors: MacReaderSpread.Colors

    var body: some View {
        if let failure = reader.online?.failure(of: spine) {
            MacReaderChapterFailureView(reader: reader, chapter: spine, message: failure, colors: colors)
        } else {
            VStack(spacing: DSSpacing.md) {
                Text(reader.chapterTitle(at: .chapterStart(spine))).font(.title2)
                if hasFailed {
                    Text(localized("章節載入失敗"))
                } else {
                    ProgressView().controlSize(.small)
                    Text(localized("載入中…"))
                }
            }
            .multilineTextAlignment(.center)
            .foregroundStyle(Color(nsColor: colors.text))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
