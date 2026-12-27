import AppKit
import YueduCoreText

/// How a scrolling book lies in its window: the text's column (or, in vertical writing, its columns'
/// length) and how much of the window it scrolls under.
struct MacStripArrangement: Equatable {
    let viewport: CGSize
    let bars: MacReaderBars
    let isVertical: Bool
    /// What a chapter's text is laid out in.
    let insets: NSEdgeInsets

    init(viewport: CGSize, style: MacReaderStyle, isVertical: Bool) {
        self.viewport = viewport
        self.isVertical = isVertical
        bars = style.bars
        insets = bars.contentInsets(pageWidth: viewport.width, isOnlyPage: true, isVertical: isVertical, scrolls: true)
    }

    var contentSize: CGSize {
        CGSize(width: max(1, viewport.width - insets.left - insets.right), height: max(1, viewport.height - insets.top - insets.bottom))
    }

    /// The part of the window the text scrolls through: between 頁首 and 頁尾, or the whole of it.
    var frame: CGRect {
        guard !isVertical else { return CGRect(origin: .zero, size: viewport) }
        let top = bars.showsHeader && bars.layout.reservesSpace(in: .header, isScrolling: true)
            ? bars.headerOffset + bars.headerExtent + DSSpacing.sm : 0
        let bottom = bars.showsFooter && bars.layout.reservesSpace(in: .footer, isScrolling: true)
            ? bars.footerOffset + bars.footerExtent + DSSpacing.sm : 0
        return CGRect(x: 0, y: top, width: viewport.width, height: max(1, viewport.height - top - bottom))
    }

    /// How much of the text the window shows, along the way it scrolls.
    var length: CGFloat { isVertical ? frame.width : frame.height }
    /// How far into that the line being read is: a place gone to lands clear of the toolbar.
    var readingInset: CGFloat {
        isVertical ? insets.right : max(DSSpacing.md, MacPageArrangement.toolbarHeight + DSSpacing.md - frame.minY)
    }
    /// The room before the first chapter, after the last, and between two.
    var gap: CGFloat { isVertical ? insets.right : max(readingInset, DSSpacing.xxl * 2) }
}

/// The chapters of a scrolling book, one after another, as far as they are laid out: the reader's own
/// chapter first, then the ones around as they come near.
///
/// Everything along the way the text scrolls is measured from where the strip starts (`top`), down
/// the page or, in vertical writing, from its right edge leftwards. Chapters laid out later change
/// what lies before them, so every change keeps the line being read where it is (`change`).
@MainActor
final class MacReaderStrip {
    enum Content {
        case text(BrowserScrollChapter)
        /// Its text is still to be fetched.
        case waiting
        /// It could not be read or laid out.
        case failed
    }

    struct Entry {
        let spine: Int
        var content: Content
        var start: CGFloat = 0
        var length: CGFloat

        var chapter: BrowserScrollChapter? {
            if case .text(let chapter) = content { chapter } else { nil }
        }
    }

    /// A place held on screen: the line that shows `offset` of the chapter, and how far below the
    /// strip's top edge it is.
    private struct Anchor {
        let spine: Int
        let offset: Int
        /// From the chapter's start, for one with no text yet, or a line's start to the top edge.
        let delta: CGFloat
    }

    let arrangement: MacStripArrangement
    let settings: ReaderRenderSettings
    private let engine: BrowserLayoutPageEngine
    private let modes: BookWritingModes?
    private(set) var entries: [Entry] = []
    private(set) var length: CGFloat = 0
    /// Where the window's part of the strip starts.
    private(set) var top: CGFloat = 0
    /// The place the reader was brought to, until they scroll: it stays put however the text around
    /// it is laid out.
    private var pin: Anchor?
    private var loading: Set<Int> = []
    /// Chapters written the other way, where this strip ends: one window scrolls one way.
    private var edges: Set<Int> = []
    private var isRetired = false
    /// Changes that came during an animated scroll, made once it ends.
    private var waitingChanges: [() -> Void] = []
    var isAnimating = false {
        didSet {
            guard !isAnimating, oldValue else { return }
            let changes = waitingChanges
            waitingChanges = []
            changes.forEach { $0() }
        }
    }
    /// The strip changed: its view places and draws it again.
    var onChange: (() -> Void)?
    /// A chapter came that has to be fetched.
    var onWaiting: ((Int) -> Void)?

    /// Chapters kept laid out on either side of the reader's.
    private static let kept = 6

    init(engine: BrowserLayoutPageEngine, modes: BookWritingModes?, arrangement: MacStripArrangement, settings: ReaderRenderSettings) {
        self.engine = engine
        self.modes = modes
        self.arrangement = arrangement
        self.settings = settings
    }

    /// The window shows another strip, or none: what is still coming for this one is dropped.
    func retire() {
        isRetired = true
        onChange = nil
        onWaiting = nil
        for entry in entries { entry.chapter?.onSnapshot = nil }
    }

    // MARK: - Going to a place

    /// Shows `place` at the reading line. Its chapter is laid out first when it is not there.
    func open(_ place: CoreTextReadingPosition) async {
        if !entries.contains(where: { $0.spine == place.spineIndex }) {
            // Somewhere else in the book: the strip starts again there.
            for entry in entries { entry.chapter?.onSnapshot = nil }
            let previous = entries
            entries = []
            await load(place.spineIndex)
            guard !isRetired else { return }
            if entries.isEmpty { entries = previous }
        }
        pin = Anchor(spine: place.spineIndex, offset: place.charOffset, delta: -arrangement.readingInset)
        change {}
    }

    /// The reader scrolled: the strip now starts at `newTop`.
    func scrolled(to newTop: CGFloat) {
        guard abs(newTop - top) > 0.01 else { return }
        pin = nil
        top = newTop
        askForText()
    }

    var furthestTop: CGFloat { max(0, length - arrangement.length) }

    // MARK: - What is where

    /// The chapter at `distance` from the strip's start.
    private func entry(at distance: CGFloat) -> Entry? {
        entries.last { $0.start <= distance } ?? entries.first
    }

    /// The line being read: the first at or below the reading line, or, scrolled to the end of the
    /// book, its end.
    var place: CoreTextReadingPosition? {
        if let pin { return CoreTextReadingPosition(spineIndex: pin.spine, charOffset: pin.offset) }
        if let last = entries.last, last.spine == engine.chapterCount - 1, let chapter = last.chapter,
           top >= furthestTop - 1, top > 0 {
            return CoreTextReadingPosition(spineIndex: last.spine, charOffset: max(0, (chapter.document.sourceText as NSString).length - 1))
        }
        return place(at: top + arrangement.readingInset)
    }

    private func place(at distance: CGFloat) -> CoreTextReadingPosition? {
        guard let entry = entry(at: distance) else { return nil }
        return CoreTextReadingPosition(spineIndex: entry.spine, charOffset: offset(at: distance - entry.start, in: entry))
    }

    private func offset(at distance: CGFloat, in entry: Entry) -> Int {
        guard let chapter = entry.chapter, distance > 0 else { return 0 }
        if arrangement.isVertical {
            return chapter.document.columnStart(atDocumentX: chapter.document.contentWidth - distance) ?? 0
        }
        return chapter.sourceOffset(at: min(distance, entry.length))
    }

    /// How far into its chapter the line that shows `offset` starts.
    private func distance(of offset: Int, in entry: Entry) -> CGFloat {
        guard let chapter = entry.chapter, offset > 0 else { return 0 }
        if arrangement.isVertical {
            return chapter.document.columnRightEdge(forCharOffset: offset).map { chapter.document.contentWidth - $0 } ?? 0
        }
        return chapter.documentY(for: offset)
    }

    /// How far down the strip the line that shows `place` starts; nil when its chapter is not here.
    private func distance(of place: CoreTextReadingPosition) -> CGFloat? {
        entries.first { $0.spine == place.spineIndex && $0.chapter != nil }.map { $0.start + distance(of: place.charOffset, in: $0) }
    }

    /// Whether the line of `place` is in the window, clear of the toolbar and with room under it.
    func shows(_ place: CoreTextReadingPosition) -> Bool {
        guard let line = distance(of: place), line >= top + arrangement.readingInset - 2 else { return false }
        return top >= furthestTop - 1 || line < top + arrangement.length - DSSpacing.xxl * 2
    }

    /// Where the window's part starts with `place` at the reading line.
    func top(showing place: CoreTextReadingPosition) -> CGFloat? {
        distance(of: place).map { min(max(0, $0 - arrangement.readingInset), furthestTop) }
    }

    /// The text the window shows of the reader's chapter, for a bookmark.
    var shownRange: ReaderPageBookmarkRange? {
        guard let place, let entry = entries.first(where: { $0.spine == place.spineIndex }), entry.chapter != nil else { return nil }
        let bottom = top + arrangement.length - entry.start
        let end = bottom >= entry.length ? nil : offset(at: bottom, in: entry)
        return ReaderPageBookmarkRange(spineIndex: place.spineIndex, startOffset: place.charOffset,
                                       endOffset: end.map { max($0, place.charOffset + 1) })
    }

    /// The reader's chapter as so many windows of text, and which of them this is.
    var chapterPage: (number: Int, count: Int)? {
        guard let place, let entry = entries.first(where: { $0.spine == place.spineIndex }), entry.chapter != nil else { return nil }
        let count = max(1, Int((entry.length / arrangement.length).rounded(.up)))
        let number = Int((top + arrangement.readingInset - entry.start) / arrangement.length) + 1
        return (min(max(1, number), count), count)
    }

    /// The chapters between `from` and `to`.
    func entries(from: CGFloat, to: CGFloat) -> [Entry] { entries.filter { $0.start < to && $0.start + $0.length > from } }

    /// The book's own colour behind the reader's chapter.
    var bookColor: NSColor? {
        guard let spine = place?.spineIndex, let chapter = entries.first(where: { $0.spine == spine })?.chapter,
              let color = chapter.pageBackground?.color?.usingColorSpace(.sRGB), color.alphaComponent == 1 else { return nil }
        return color
    }

    // MARK: - Changing

    /// Makes `edit`, then puts the line being read back where it was.
    private func change(_ edit: @escaping () -> Void) {
        guard !isRetired else { return }
        if isAnimating {
            waitingChanges.append { [weak self] in self?.change(edit) }
            return
        }
        let anchor = pin ?? visibleAnchor()
        edit()
        measure()
        if let anchor, let entry = entries.first(where: { $0.spine == anchor.spine }) {
            top = min(max(0, entry.start + distance(of: anchor.offset, in: entry) + anchor.delta), furthestTop)
        } else {
            top = min(top, furthestTop)
        }
        askForText()
        onChange?()
    }

    private func visibleAnchor() -> Anchor? {
        let line = top + arrangement.readingInset
        guard let entry = entry(at: line) else { return nil }
        let offset = offset(at: line - entry.start, in: entry)
        return Anchor(spine: entry.spine, offset: offset, delta: top - entry.start - distance(of: offset, in: entry))
    }

    private func measure() {
        var start = arrangement.gap
        for index in entries.indices {
            if let chapter = entries[index].chapter {
                entries[index].length = max(1, arrangement.isVertical ? chapter.document.contentWidth : chapter.document.contentHeight)
            }
            entries[index].start = start
            start += entries[index].length + arrangement.gap
        }
        length = max(start, arrangement.length)
    }

    // MARK: - Laying out

    /// Asks for the text around the window, and for the chapters next to it as it comes near them.
    private func askForText() {
        guard !isRetired, let first = entries.first, let last = entries.last else { return }
        let window = arrangement.length
        for entry in entries {
            guard let chapter = entry.chapter, chapter.isViewportDriven else { continue }
            let from = max(0, top - entry.start), to = min(entry.length, top + window - entry.start)
            if from < to {
                let isPinned = pin?.spine == entry.spine
                chapter.requestViewport(CGRect(x: 0, y: from, width: arrangement.contentSize.width, height: to - from),
                                        anchorOffset: isPinned ? pin?.offset : nil)
            } else if to < -2 * window || from > entry.length + 2 * window {
                chapter.discardViewportResources()
            }
        }
        if last.start + last.length < top + 2.5 * window { request(last.spine + 1) }
        if first.start > top - 1.5 * window { request(first.spine - 1) }
    }

    private func request(_ spine: Int) {
        guard (0..<engine.chapterCount).contains(spine), !loading.contains(spine), !edges.contains(spine),
              !entries.contains(where: { $0.spine == spine }) else { return }
        Task { await load(spine) }
    }

    /// Lays `spine` out and puts it in its place.
    private func load(_ spine: Int) async {
        guard loading.insert(spine).inserted else { return }
        defer { loading.remove(spine) }
        if let modes, await modes.scrollWritingMode(forSpine: spine).isVertical != arrangement.isVertical {
            edges.insert(spine)
            return
        }
        let content = await content(of: spine)
        guard !isRetired, let content else { return }
        place(content, at: spine)
        if case .waiting = content { onWaiting?(spine) }
    }

    /// Nil when the work was dropped for good.
    private func content(of spine: Int) async -> Content? {
        // The engine drops every layout it is preparing when anything about the book changes, whoever
        // still waits for it: it is asked again while this strip is the one shown.
        while !isRetired, !engine.isReaderClosed {
            do {
                return .text(try await engine.makeScrollChapter(at: spine, settings: settings, contentSize: arrangement.contentSize))
            } catch is BrowserChapterContentPending {
                return .waiting
            } catch is CancellationError {
                await Task.yield()
            } catch {
                AppLogger.render("Scrolling chapter could not be laid out", context: ["spine": spine, "error": "\(error)"])
                return .failed
            }
        }
        return nil
    }

    private func place(_ content: Content, at spine: Int) {
        if case .text(let chapter) = content, chapter.isViewportDriven {
            chapter.onSnapshot = { [weak self, weak chapter] snapshot in
                guard let self, let chapter else { return }
                self.change { chapter.apply(snapshot) }
            }
        }
        change { [self] in
            let entry = Entry(spine: spine, content: content, length: arrangement.length * 0.6)
            if let index = entries.firstIndex(where: { $0.spine == spine }) {
                entries[index] = entry
            } else {
                entries.insert(entry, at: entries.firstIndex { $0.spine > spine } ?? entries.endIndex)
            }
            letGoOfDistantChapters()
        }
    }

    /// A book is read for hundreds of chapters: the ones far behind are let go.
    private func letGoOfDistantChapters() {
        guard let reading = pin?.spine ?? entry(at: top)?.spine else { return }
        for entry in entries where abs(entry.spine - reading) > Self.kept {
            entry.chapter?.onSnapshot = nil
            engine.discardScrollChapter(at: entry.spine)
        }
        entries.removeAll { abs($0.spine - reading) > Self.kept }
    }

    /// A chapter's text arrived, did not, or is another now (a module's comments): the ones that
    /// changed are laid out again in place.
    func refresh() async {
        for entry in entries {
            guard !isRetired, !loading.contains(entry.spine) else { continue }
            loading.insert(entry.spine)
            let content = await content(of: entry.spine)
            loading.remove(entry.spine)
            guard let content, !isRetired else { continue }
            switch (content, entry.content) {
            case (.waiting, .waiting), (.failed, .failed): continue
            case (.text(let new), .text(let old)) where new === old: continue
            default: place(content, at: entry.spine)
            }
        }
    }

    // MARK: - Moving by keys

    /// Where the window's part starts a screen (1, -1) or part of one further on; nil at the end.
    func target(by screens: CGFloat) -> CGFloat? {
        // The last line stays on, for the eye to find.
        let step = max(arrangement.length - arrangement.readingInset - DSSpacing.xl, arrangement.length / 2)
        let target = min(max(0, top + screens * step), furthestTop)
        return abs(target - top) < 1 ? nil : target
    }

    /// Whether `spine` starts another strip: it is written the other way.
    func endsAt(_ spine: Int) -> Bool { edges.contains(spine) }
}
