import AppKit
import YueduCoreText

/// What a page shows over its text: what is selected, the search result, the highlights and
/// underlines, and which of the pages have a bookmark.
struct MacReaderPageMarks: Equatable {
    var selection: NSRange?
    var searchHit: NSRange?
    /// The sentence being read aloud, and how it is washed.
    var spoken: NSRange?
    var spokenStyle: ReaderPlaybackHighlightStyle?
    var annotations: [CoreTextTextAnnotation] = []
    /// The pages with a bookmark, by their place in the spread.
    var bookmarkedPages: Set<Int> = []
}

/// The marks over one page, in a clear view above it: a selection being dragged redraws this and
/// not the page's text. Highlights, underlines, note badges and the bookmark's ribbon are drawn
/// as on iOS (`AnnotationRenderer`, `ReaderBookmarkRibbon`).
///
/// The ribbon hangs where the toolbar lies, so it shows once the toolbar has gone; until then the
/// toolbar's own bookmark button says the same.
final class MacReaderMarksView: NSView {
    private var list: DisplayList?
    private var marks = MacReaderPageMarks()
    private var annotations = AnnotationRenderer.PageMarks()
    private let ribbon = MacReaderRibbonView()
    /// The page's text colour, which the badges are drawn in.
    private var ink: NSColor = .textColor

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        ribbon.frame = bounds
        ribbon.autoresizingMask = [.width, .height]
        ribbon.isHidden = true
        ribbon.alphaValue = 0
        addSubview(ribbon)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func toolbarCoversPage(_ covers: Bool) {
        ribbon.animator().alphaValue = covers ? 0 : 1
    }

    /// Shows `marks` on the page at reading-order `index` of `spread`.
    func show(_ marks: MacReaderPageMarks, onPage index: Int, of spread: MacReaderSpread) {
        let page = spread.pages[index]
        guard case .page(let list, _) = page.content, let range = page.range else {
            needsDisplay = true
            self.list = nil
            annotations = .init()
            ribbon.isHidden = true
            return
        }
        show(marks, on: list, range: range, ink: spread.colors.text)
        ribbon.isHidden = !marks.bookmarkedPages.contains(index)
    }

    /// Shows `marks` over `list`, which holds the text of `range`.
    func show(_ marks: MacReaderPageMarks, on list: DisplayList, range: ReaderPageBookmarkRange, ink: NSColor) {
        needsDisplay = true
        self.list = list
        self.marks = marks
        self.ink = ink
        annotations = AnnotationRenderer.marks(for: marks.annotations, spineIndex: range.spineIndex, in: list) { offset in
            range.contains(CoreTextReadingPosition(spineIndex: range.spineIndex, charOffset: offset))
        }
    }

    /// The highlight whose note badge is at `point`, in this view.
    func note(at point: CGPoint) -> UUID? {
        annotations.noteMarkers.first { $0.badgeRect.contains(point) }?.annotationID
    }

    var isVertical: Bool { annotations.isVertical }

    override func draw(_ dirtyRect: NSRect) {
        guard let list, let context = NSGraphicsContext.current?.cgContext else { return }
        if let hit = marks.searchHit {
            AnnotationRenderer.fill(BrowserTextGeometry.rects(in: list, range: hit), color: ReaderMarkColor.searchHit, context: context)
        }
        for (key, rects) in annotations.layers {
            switch key.style {
            case .highlight:
                AnnotationRenderer.fill(rects, color: AnnotationRenderer.highlightFill(key.color), context: context)
            case .underline:
                AnnotationRenderer.underline(rects, color: AnnotationRenderer.underlineColor,
                                             isVertical: annotations.isVertical, context: context)
            }
        }
        if let spoken = marks.spoken, let style = marks.spokenStyle {
            let rects = BrowserTextGeometry.rects(in: list, range: spoken).map { $0.insetBy(dx: -1, dy: -1) }
            if let box = style.box {
                for rect in rects { ReaderHighlightBox.fill(rect: rect, baseColor: box.color, style: box.style, in: context) }
            } else {
                AnnotationRenderer.fill(rects, color: style.fillColor, context: context)
            }
        }
        if let selection = marks.selection {
            AnnotationRenderer.fill(BrowserTextGeometry.rects(in: list, range: selection),
                                    color: .controlAccentColor.withAlphaComponent(0.3), context: context)
        }
        for marker in annotations.noteMarkers {
            AnnotationRenderer.drawNoteBadge(in: marker.badgeRect, ink: ink, context: context)
        }
    }
}

private final class MacReaderRibbonView: NSView {
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        ReaderBookmarkRibbon.draw(in: bounds, context: context)
    }
}
