import UIKit
import YueduCoreText

/// A page's text under the finger, and what is drawn over it: marks, notes and its part of the
/// selection, which `BrowserTextSelectionController` holds. Reuses the reader's annotation visuals
/// and persistence requests; only the geometry comes from the browser display list.
@MainActor
final class BrowserTextInteractionController: NSObject {
    private weak var page: BrowserLayoutPageView?
    private(set) var source: NSAttributedString
    /// The chapter's paragraphs, which selection extends to and VoiceOver
    /// starts a line at (`BrowserLayoutPageView.accessibilityPageText`).
    private(set) var paragraphRanges: [NSRange]
    private(set) var spineIndex: Int
    private(set) var isBound = true
    /// The host's, shared by every tile, or this page's own.
    private(set) var selectionController: BrowserTextSelectionController!
    private let ownsSelection: Bool
    var selection: TextSelectionInteractor { selectionController.selection }
    private let selectionOverlay = InteractionOverlayView()
    private let noteOverlay = NoteMarkerOverlayView()
    private var annotationOverlays: [LayerKey: InteractionOverlayView] = [:]

    var annotations: [CoreTextTextAnnotation] = [] {
        didSet { refreshAnnotations() }
    }

    init(page: BrowserLayoutPageView, sourceText: String, spineIndex: Int, paragraphRanges: [NSRange] = [],
         sharedSelection: BrowserTextSelectionController? = nil) {
        self.page = page
        self.source = NSAttributedString(string: sourceText)
        self.paragraphRanges = paragraphRanges
        self.spineIndex = spineIndex
        ownsSelection = sharedSelection == nil
        super.init()
        selectionController = sharedSelection
            ?? BrowserTextSelectionController(view: page) { [weak self] in self.map { [$0] } ?? [] }
        selectionOverlay.fillColor = selection.selectionFillColor
        selectionOverlay.handleColor = selection.handleColor
        page.addSubview(selectionOverlay)
        page.addSubview(noteOverlay)
        layout()
    }

    func layout() {
        guard let page else { return }
        selectionOverlay.frame = page.bounds
        noteOverlay.frame = page.bounds
        for overlay in annotationOverlays.values { overlay.frame = page.bounds }
    }

    func sourceRange(at point: CGPoint, nearest: Bool = false) -> NSRange? {
        guard let page else { return nil }
        return BrowserTextGeometry.range(at: point, in: page.displayList, source: source.string as NSString, nearest: nearest)
    }

    func begin(at point: CGPoint) {
        guard let range = sourceRange(at: point) else { return }
        selectionController.begin(at: range.location, on: self)
    }

    func finish() { selectionController.finish() }

    func clear() { selectionController.clear() }

    /// Keep the overlays attached, but release all source state before a continuous tile
    /// changes chapters. The host's selection stays: it is the chapter's, not this tile's.
    func resetBinding() {
        if ownsSelection { selectionController.invalidate() }
        source = NSAttributedString(string: "")
        paragraphRanges = []
        spineIndex = -1
        isBound = false
        annotations = []
    }

    func bind(sourceText: String, spineIndex: Int, paragraphRanges: [NSRange]) {
        precondition(!isBound)
        source = NSAttributedString(string: sourceText)
        self.spineIndex = spineIndex
        self.paragraphRanges = paragraphRanges
        isBound = true
    }

    func ownsTap(at point: CGPoint) -> Bool {
        selection.hasSelection || annotation(at: point) != nil || note(at: point) != nil
    }

    @discardableResult
    func tap(at point: CGPoint) -> Bool {
        if selection.hasSelection { clear(); return true }
        if let note = note(at: point) { selectionController.requestNote(note, on: self); return true }
        if let annotation = annotation(at: point) {
            selectionController.select(annotation, on: self)
            return true
        }
        return false
    }

    func refreshAnnotations() {
        guard let page else { return }
        let marks = AnnotationRenderer.marks(for: annotations, spineIndex: spineIndex, in: page.displayList) {
            NSLocationInRange($0, page.pageSourceRange)
        }
        let layers = marks.layers
        for key in Array(annotationOverlays.keys) where layers[key] == nil {
            annotationOverlays.removeValue(forKey: key)?.removeFromSuperview()
        }
        for (key, rects) in layers {
            let overlay = annotationOverlays[key] ?? InteractionOverlayView(frame: page.bounds)
            if overlay.superview == nil { page.insertSubview(overlay, belowSubview: selectionOverlay) }
            overlay.showsHandles = false
            overlay.apply(layer: .init(rects: rects, style: key.style, color: key.color), isVertical: marks.isVertical)
            annotationOverlays[key] = overlay
        }
        noteOverlay.markers = marks.noteMarkers
        selectionController.pageChanged(self)
    }

    private func annotation(at point: CGPoint) -> CoreTextTextAnnotation? {
        guard let page else { return nil }
        return AnnotationRenderer.annotation(at: point, among: annotations, spineIndex: spineIndex, in: page.displayList)
    }

    private func note(at point: CGPoint) -> CoreTextTextAnnotation? {
        guard let marker = noteOverlay.markers.first(where: { NoteMarkerGeometry.tapRect(for: $0.badgeRect).contains(point) }) else { return nil }
        return annotations.first { $0.id == marker.annotationID }
    }

    // MARK: - The page's part of the selection

    /// Draws what of `range` is on this page. A handle is given in `view`'s space, for the part of
    /// it that hangs over from the page next to this one; its own text places it otherwise.
    func drawSelection(_ range: NSRange?, spineIndex selected: Int, start: CGPoint?, end: CGPoint?, in view: UIView?) {
        guard let page else { return }
        let range = selected == spineIndex ? range : nil
        let list = page.displayList
        let isShown = view.map(page.isDescendant(of:)) ?? false
        func handle(_ shared: CGPoint?, at offset: Int, isEnd: Bool) -> CGPoint? {
            BrowserTextGeometry.caret(at: offset, isEnd: isEnd, in: list)
                ?? (isShown ? shared.map { page.convert($0, from: view) } : nil)
        }
        selectionOverlay.selectionRects = range.map { BrowserTextGeometry.rects(in: list, range: $0) } ?? []
        selectionOverlay.startHandlePoint = range.flatMap { handle(start, at: $0.location, isEnd: false) }
        selectionOverlay.endHandlePoint = range.flatMap { handle(end, at: NSMaxRange($0), isEnd: true) }
        page.hasActiveSelection = selection.hasSelection
    }

    func caret(at offset: Int, isEnd: Bool, in view: UIView) -> CGPoint? {
        guard let page, page.isDescendant(of: view) else { return nil }
        return BrowserTextGeometry.caret(at: offset, isEnd: isEnd, in: page.displayList).map { page.convert($0, to: view) }
    }

    func selectionRects(for range: NSRange, in view: UIView) -> [CGRect] {
        guard let page, page.isDescendant(of: view) else { return [] }
        return BrowserTextGeometry.rects(in: page.displayList, range: range).map { page.convert($0, to: view) }
    }

    func text(nearest point: CGPoint, in view: UIView) -> NSRange? {
        page.flatMap { sourceRange(at: $0.convert(point, from: view), nearest: true) }
    }

    /// How far `point` is outside the page; 0 on it.
    func distance(to point: CGPoint, in view: UIView) -> CGFloat {
        guard let page else { return .greatestFiniteMagnitude }
        let local = page.convert(point, from: view), bounds = page.bounds
        return hypot(max(bounds.minX - local.x, 0, local.x - bounds.maxX), max(bounds.minY - local.y, 0, local.y - bounds.maxY))
    }
}
