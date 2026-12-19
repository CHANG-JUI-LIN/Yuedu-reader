import YueduCoreText
import CoreText
import Foundation

/// One chapter on the browser engine.
///
/// A vertical-writing chapter carries its final, fully laid-out document. A
/// viewport-driven chapter lays out on its `layoutOwner`'s thread: the scroll
/// host asks for regions with `requestViewport` and keeps scrolling with the
/// snapshot it has; each laid-out snapshot comes back through `onSnapshot`, and
/// the host installs it with `apply` inside its geometry transaction.
final class BrowserScrollChapter {
    let spineIndex: Int
    private(set) var document: BrowserScrollDocument
    /// Lays this chapter out off the main thread; nil for a final document.
    let layoutOwner: BrowserViewportLayoutOwner?
    /// The committed geometry of a viewport-driven chapter.
    private(set) var snapshot: BrowserViewportSnapshot?
    private(set) var layoutRevision: UInt64 = 0
    let writingMode: ReaderWritingMode
    let attributedString: NSAttributedString
    let backgroundColor: PlatformColor
    let usesReaderBackground: Bool
    let paragraphRanges: [NSRange]
    /// The units of the chapter's text 整章翻譯 was offered (`BrowserReaderTranslation`); none
    /// without translation on.
    let textUnits: [BrowserTextUnit]
    let mediaAttachments: [Int: EPUBMediaAttachment]
    /// The picture characters of the chapter's source text.
    let pictureOffsets: BrowserPictureOffsets
    /// The html/body background's image, decoded for display. The host draws the
    /// page background behind the chapter; the chapter's documents leave it out.
    let pageBackgroundImage: PlatformImage?
    /// Each snapshot the layout thread publishes, on the main actor. The scroll
    /// engine installs this so the host can read the visible anchor before the
    /// geometry changes; without it a snapshot is applied as it arrives.
    var onSnapshot: ((BrowserViewportSnapshot) -> Void)?

    private enum Request {
        case layout(CGRect, anchorOffset: Int?)
        case discard
    }
    /// One request at a time; while it runs, only the latest next one is kept.
    private var inFlight: Task<Void, Never>?
    private var inFlightRequest: Request?
    private var pending: Request?
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []

    init(spineIndex: Int, document: BrowserScrollDocument, writingMode: ReaderWritingMode = .horizontal, backgroundColor: PlatformColor, usesReaderBackground: Bool, paragraphRanges: [NSRange] = [], textUnits: [BrowserTextUnit] = [], mediaAttachments: [Int: EPUBMediaAttachment] = [:], pictureOffsets: BrowserPictureOffsets = BrowserPictureOffsets([])) {
        self.paragraphRanges = paragraphRanges
        self.textUnits = textUnits
        self.pictureOffsets = pictureOffsets
        self.mediaAttachments = mediaAttachments
        self.spineIndex = spineIndex
        self.document = document
        self.writingMode = writingMode
        self.backgroundColor = backgroundColor
        self.usesReaderBackground = usesReaderBackground
        layoutOwner = nil
        pageBackgroundImage = nil
        attributedString = NSAttributedString(string: document.sourceText)
    }

    /// A viewport-driven chapter, starting from the snapshot its owner published.
    init(spineIndex: Int, layoutOwner: BrowserViewportLayoutOwner, snapshot: BrowserViewportSnapshot,
         backgroundColor: PlatformColor, usesReaderBackground: Bool, pageBackgroundImage: PlatformImage? = nil,
         mediaAttachments: [Int: EPUBMediaAttachment] = [:]) {
        self.spineIndex = spineIndex
        self.layoutOwner = layoutOwner
        self.snapshot = snapshot
        document = snapshot.document
        writingMode = .horizontal
        self.backgroundColor = backgroundColor
        self.usesReaderBackground = usesReaderBackground
        self.pageBackgroundImage = pageBackgroundImage
        paragraphRanges = layoutOwner.facts.paragraphRanges
        textUnits = layoutOwner.facts.textUnits
        pictureOffsets = layoutOwner.facts.pictureOffsets
        self.mediaAttachments = mediaAttachments
        attributedString = NSAttributedString(string: layoutOwner.facts.sourceText)
    }

    deinit { inFlight?.cancel() }

    var isViewportDriven: Bool { layoutOwner != nil }
    var facts: BrowserViewportChapterFacts? { layoutOwner?.facts }
    /// What the host paints behind a viewport-driven chapter; nil when the
    /// reader's own background image replaces the publication's.
    var pageBackground: BrowserPageBackground? { usesReaderBackground ? nil : facts?.pageBackground }
    /// Laid-out region of the committed snapshot; `.null` when nothing is.
    var materializedBounds: CGRect { snapshot?.materializedBounds ?? .null }
    var retainedLineCount: Int { snapshot?.retainedLineCount ?? 0 }
    var hasViewportWork: Bool { inFlight != nil }

    func documentY(for offset: Int) -> CGFloat {
        snapshot?.documentY(for: offset) ?? document.documentY(forCharOffset: offset)
    }

    func sourceOffset(at y: CGFloat) -> Int {
        snapshot?.sourceOffset(at: y) ?? document.charOffset(atDocumentY: y)
    }

    /// Whether the committed snapshot has laid out the line that shows `offset`, which is
    /// what an anchored request and a restore wait for. That line holds the first character
    /// at or after `offset` that a line draws: an offset between items (a paragraph break, the
    /// space an image stands in) belongs to the line after it. When no text follows — an
    /// image- or video-only chapter, a chapter that ends in pictures — no line will ever
    /// show it and there is nothing to wait for.
    ///
    /// `documentPoint(forCharOffset:)` alone never said yes there, so every layout that
    /// arrived requested itself again and re-applied the restore, about 4000 times a second
    /// on 剑来's cover, maps and video pages: the scroll was pinned and shook in place.
    func hasLaidOutLine(showing offset: Int) -> Bool {
        if document.documentPoint(forCharOffset: offset) != nil { return true }
        let text = attributedString.string as NSString
        let start = min(max(0, offset), text.length)
        let next = text.rangeOfCharacter(from: Self.lineCharacters,
                                         range: NSRange(location: start, length: text.length - start))
        guard next.location != NSNotFound else { return true }
        return document.documentPoint(forCharOffset: next.location) != nil
    }

    /// Characters a text line draws: not white space, and not the stand-in for an object.
    private static let lineCharacters = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "\u{FFFC}")).inverted

    /// Asks the layout thread for `bounds` and a runway around it, unless the
    /// committed snapshot already covers them. Never waits: until the snapshot
    /// arrives, the region shows what the current one has (no text where
    /// nothing is laid out yet), which is the chosen trade-off for a scroll
    /// frame that never lays out.
    @MainActor
    func requestViewport(_ bounds: CGRect, anchorOffset: Int? = nil) {
        guard isViewportDriven else { return }
        // What the chapter will hold once its requests land: the last one's region, or
        // nothing after a retirement; the committed snapshot only when none is on its
        // way. A layout still on its way replaces the committed region with its own, so
        // a quick reversal into a region committed now would otherwise land blank.
        let covered = switch pending ?? inFlightRequest {
        case .discard?: false
        case .layout(let region, _)?: region.contains(bounds)
        case nil: materializedBounds.contains(bounds)
        }
        if covered, anchorOffset.map(hasLaidOutLine(showing:)) ?? true { return }
        submit(.layout(bounds.insetBy(dx: 0, dy: -min(900, max(300, bounds.height * 0.5))), anchorOffset: anchorOffset))
    }

    /// Retires resident lines and their drawing resources; geometry stays.
    @MainActor
    func discardViewportResources() {
        guard isViewportDriven, retainedLineCount > 0 || inFlight != nil else { return }
        submit(.discard)
    }

    /// Installs a published snapshot. The scroll host calls this inside its
    /// geometry transaction, after reading the visible anchor.
    func apply(_ snapshot: BrowserViewportSnapshot) {
        self.snapshot = snapshot
        document = snapshot.document
        layoutRevision &+= 1
    }

    /// Tests and explicit readiness checks only — never awaited from a scroll callback.
    /// On the main actor, where `inFlight` and `idleWaiters` are written.
    @MainActor
    func waitForViewportIdle() async {
        while inFlight != nil {
            await withCheckedContinuation { idleWaiters.append($0) }
        }
    }

    /// On the main actor, like the request state it reads and writes.
    @MainActor
    private func submit(_ request: Request) {
        guard inFlight == nil else { pending = request; return }
        guard let layoutOwner else { return }
        let spine = spineIndex
        inFlightRequest = request
        inFlight = Task { @MainActor [weak self] in
            var published: BrowserViewportSnapshot?
            switch request {
            case .layout(let bounds, let anchorOffset):
                let start = SourcePerfTrace.now
                do {
                    published = try await layoutOwner.layout(in: bounds, anchorOffset: anchorOffset)
                    SourcePerfTrace.record("browser.viewport.layout", "spine=\(spine) demand=\(bounds)",
                                           since: start, thresholdMs: 0)
                } catch is CancellationError {
                } catch HTMLLayoutError.cancelled {
                } catch {
                    // The committed snapshot stays; the next request for this
                    // region lays it out again.
                    AppLogger.render("browser viewport layout failed",
                                     context: ["spine": "\(spine)", "error": String(describing: error)])
                }
            case .discard:
                published = await layoutOwner.discardRenderingResources()
            }
            guard let self else { return }
            let next = pending
            pending = nil
            inFlight = nil
            inFlightRequest = nil
            if let published, !Task.isCancelled {
                if let onSnapshot { onSnapshot(published) } else { apply(published) }
            }
            // A request made while delivering reflects the newer viewport.
            if inFlight == nil, let next { submit(next) }
            if inFlight == nil {
                let waiters = idleWaiters
                idleWaiters.removeAll()
                waiters.forEach { $0.resume() }
            }
        }
    }
}

struct BrowserScrollTile {
    let chapter: BrowserScrollChapter
    let documentRect: CGRect
    let charRange: CFRange
}

extension BrowserScrollDocument {
    /// Document-space right edge of the vertical-writing column that shows `charOffset`: the
    /// item holding it, or else the first one after it — `documentY(forCharOffset:)`'s rule,
    /// along the axis vertical writing advances on. `documentPoint(forCharOffset:)` answers only
    /// for an offset inside a text item, and a restore must not turn an offset between items
    /// (a paragraph break) into the start of the tile.
    func columnRightEdge(forCharOffset charOffset: Int) -> CGFloat? {
        var after: (location: Int, edge: CGFloat)?
        for item in displayList.items {
            guard let (range, rect) = Self.columnGeometry(of: item) else { continue }
            if NSLocationInRange(charOffset, range) { return rect.maxX }
            if range.location >= charOffset, range.location < after?.location ?? .max {
                after = (range.location, rect.maxX)
            }
        }
        return after?.edge
    }

    /// The first character of the vertical-writing column at document-space `x`, found by `x`
    /// alone: what `columnRightEdge(forCharOffset:)` puts back at the same edge. The selection
    /// hit test measures distance in both axes, so a column ending above the viewport's middle
    /// lost to its full-length neighbour across the margin, and every reopen stepped back a
    /// column (2026-10-15).
    func columnStart(atDocumentX x: CGFloat) -> Int? {
        var best: (distance: CGFloat, location: Int)?
        for item in displayList.items {
            guard let (location, rect) = Self.columnPlace(of: item) else { continue }
            let distance = max(0, rect.minX - x, x - rect.maxX)
            let isBetter = best.map {
                distance < $0.distance || (distance == $0.distance && location < $0.location)
            } ?? true
            if isBetter { best = (distance, location) }
        }
        return best?.location
    }

    /// The place a column shows, as the package reads one off a page (`charOffset(atDocumentY:)`):
    /// its first character. A column of 整章翻譯's text shows the last character of the paragraph
    /// the text stands with, so a place read off it goes back to that paragraph, not past the
    /// text to the next one.
    private static func columnPlace(of item: DisplayItem) -> (Int, CGRect)? {
        if case .text(let text) = item, text.isAddedContent {
            return (max(0, text.sourceRange.location - 1), text.rect.rawValue)
        }
        return columnGeometry(of: item).map { ($0.0.location, $0.1) }
    }

    /// What a column is made of, with the source it shows: text, and images other than the page's
    /// background — the items `documentY(forCharOffset:)` counts.
    private static func columnGeometry(of item: DisplayItem) -> (NSRange, CGRect)? {
        switch item {
        case .text(let text) where text.sourceRange.length > 0:
            return (text.sourceRange, text.rect.rawValue)
        case .image(let image) where !image.isBackgroundPaint:
            return (image.sourceRange, image.rect.rawValue)
        default:
            return nil
        }
    }
}
