import AppKit
import CryptoKit
import Observation
import YueduCoreText

/// One EPUB open in a Mac reader window: the browser engine laying it out, and the place the
/// reader is at.
///
/// The place is a reading position (`spineIndex`, `charOffset`), never a page number: pages
/// move when a chapter is laid out or the window changes size, and the page shown is found
/// from the place each time.
@MainActor
@Observable
final class MacReaderSession {
    /// The book's spine chapters by title, for the table of contents.
    private(set) var chapterTitles: [String] = []
    private(set) var content: BrowserPageContent?
    /// The shown page's text, for VoiceOver.
    private(set) var pageText = ""
    /// 0...1 through the book, by chapter size (`BookContentUnits`).
    private(set) var progress: Double = 0
    /// Whether the book reads right to left (vertical writing): its next page is to the left.
    private(set) var readsRightToLeft = false
    private(set) var position = CoreTextReadingPosition.chapterStart(0)
    private(set) var failure: String?

    @ObservationIgnored private var engine: BrowserLayoutPageEngine?
    @ObservationIgnored private var publication: PublicationSession?
    @ObservationIgnored private var opening: Task<Void, Never>?
    @ObservationIgnored private var pageIndex = 0
    /// The size the window last settled at; a layout for an older size gives way to it.
    @ObservationIgnored private var requestedSize: CGSize = .zero
    /// The chapter a backward turn entered before all of it was laid out: once it is, the reader
    /// is on its last page, not its first.
    @ObservationIgnored private var landsOnChapterEnd: Int?
    /// The place is not laid out yet, so `pageIndex` is only an estimate (`show(_:)`).
    @ObservationIgnored private var placeIsPending = false
    /// Turns asked for while the page they start from was not known yet; made once it is.
    @ObservationIgnored private var pendingTurn = 0
    @ObservationIgnored private let bookID: String
    @ObservationIgnored private let fileURL: URL

    init(fileURL: URL, bookID: String, from start: CoreTextReadingPosition = .chapterStart(0)) {
        self.fileURL = fileURL
        self.bookID = bookID
        position = start
    }

    /// Lays the book out at `size`: opens it the first time, lays it out again when the window
    /// settles at a new size, and keeps the place either way.
    func layOut(at size: CGSize) async {
        guard size.width > 0, size.height > 0 else { return }
        requestedSize = size
        if engine == nil {
            if opening == nil {
                let start = position
                opening = Task { await self.open(at: size, from: start) }
            }
            await opening?.value
        }
        guard let engine, size == requestedSize, size != engine.renderSize else { return }
        await engine.invalidateLayout(newSize: size, ensuringSpine: position.spineIndex)
        guard size == requestedSize else { return }
        show(position)
        makePendingTurn()
    }

    private func open(at size: CGSize, from start: CoreTextReadingPosition) async {
        do {
            let session = try await PublicationSession.open(sourceURL: fileURL,
                                                             cacheDirectory: Self.cacheDirectory(for: fileURL))
            let resource = EPUBBrowserLayoutResourceAdapter(session: session)
            let modes = await BookWritingModes.resolve(session: session, resource: resource)
            var settings = Self.renderSettings()
            settings.writingMode = modes.direction.principalMode
            let behind = MacBookProgressEngine(chapterCount: resource.chapterCount) { index in
                do {
                    return try await session.chapterDataSize(at: index)
                } catch {
                    // Progress counts the chapter as empty; its pages still lay out.
                    AppLogger.error("Chapter size could not be read for progress", error: error, context: ["spine": index])
                    return 0
                }
            }
            let engine = BrowserLayoutPageEngine(resource: resource, delegate: behind, settings: settings, mode: .browserAuto)
            engine.writingModes = modes
            engine.onChapterReady = { [weak self] spine in self?.chapterBecameReady(spine) }
            publication = session
            readsRightToLeft = modes.direction.isRTL
            chapterTitles = (0..<resource.chapterCount).map { resource.chapterTitle(at: $0) }
            await engine.start(renderSize: size, bookId: bookID)
            #if DEBUG
            let start = Self.checkStart ?? start
            #endif
            await engine.preloadChapter(at: start.spineIndex)
            // Only now does the session answer the engine: a chapter reported ready while the
            // book was opening would otherwise show its first page before the reader's own place.
            self.engine = engine
            show(start)
            #if DEBUG
            for _ in 0..<UserDefaults.standard.integer(forKey: "mac-turn-pages") { turn(by: 1) }
            for _ in 0..<UserDefaults.standard.integer(forKey: "mac-turn-back") { turn(by: -1) }
            #endif
        } catch {
            AppLogger.error("Mac reader could not open the book", error: error, context: ["file": fileURL.lastPathComponent])
            failure = error.localizedDescription
        }
    }

    #if DEBUG
    /// `-mac-start-spine <n>`: the chapter a book opened with `-mac-open-book` starts at.
    private static var checkStart: CoreTextReadingPosition? {
        UserDefaults.standard.object(forKey: "mac-start-spine") == nil ? nil
            : .chapterStart(UserDefaults.standard.integer(forKey: "mac-start-spine"))
    }

    /// `-mac-snapshot-page <path>`: every page shown is also drawn into `<path>-<spine>-<offset>.png`.
    private func snapshotForCheck(_ shown: BrowserPageContent) {
        guard let path = UserDefaults.standard.string(forKey: "mac-snapshot-page"),
              case .page(_, let start) = shown, let engine else { return }
        let view = MacReaderPageView(frame: CGRect(origin: .zero, size: engine.renderSize))
        view.content = shown
        view.writeSnapshot(to: URL(fileURLWithPath: "\(path)-\(start.spineIndex)-\(start.charOffset).png"))
    }
    #endif

    /// Turns `delta` pages toward the end of the book (negative: toward its start).
    ///
    /// A turn is made from a page known exactly. While the place waits for its layout, or a
    /// backward turn waits for its chapter's end, the turn waits too; so does a forward turn out
    /// of a chapter whose later pages are still being laid out (it would skip them).
    func turn(by delta: Int) {
        guard let engine, engine.totalPages > 0 else { return }
        if placeIsPending || landsOnChapterEnd != nil {
            pendingTurn += delta
            return
        }
        let target = min(max(pageIndex + delta, 0), engine.totalPages - 1)
        guard target != pageIndex else { return }
        let current = engine.localPosition(for: pageIndex).spineIndex
        let targetSpine = engine.localPosition(for: target).spineIndex
        if delta > 0, targetSpine != current, !engine.chapterIsLaidOut(current) {
            pendingTurn += delta
            return
        }
        if delta < 0, targetSpine != current, !engine.chapterIsLaidOut(targetSpine) {
            // Its first pages may be published already; its end is what the turn lands on.
            landsOnChapterEnd = targetSpine
            pageIndex = target
            _ = engine.pageContent(at: target)  // starts the chapter's layout if nothing has
            content = .loading(chapterTitle: chapterTitles[targetSpine], position: nil)
            return
        }
        showPage(target)
    }

    /// Opens chapter `spineIndex` at its first page.
    func openChapter(_ spineIndex: Int) async {
        guard let engine, chapterTitles.indices.contains(spineIndex) else { return }
        landsOnChapterEnd = nil
        pendingTurn = 0
        await engine.preloadChapter(at: spineIndex)
        show(.chapterStart(spineIndex))
    }

    /// A chapter laid out (its first page, or all of it) moves the pages after it: the page
    /// shown is found again from the place.
    private func chapterBecameReady(_ spine: Int?) {
        guard let engine else { return }
        if let end = landsOnChapterEnd {
            guard let last = engine.lastPageIndex(ofChapter: end) else { return }
            guard engine.chapterIsLaidOut(end) else {
                // Its first pages alone are not its end: the loading page stays, at the index
                // the chapter's end has now.
                pageIndex = last
                return
            }
            landsOnChapterEnd = nil
            showPage(last)
        } else {
            show(position)
        }
        makePendingTurn()
    }

    /// The turns that waited for the page they start from, once it is known.
    private func makePendingTurn() {
        guard pendingTurn != 0, !placeIsPending, landsOnChapterEnd == nil else { return }
        let delta = pendingTurn
        pendingTurn = 0
        turn(by: delta)
    }

    private func show(_ place: CoreTextReadingPosition) {
        guard let engine, engine.totalPages > 0 else { return }
        guard let page = engine.pageIndex(for: place) else {
            // The chapter is not laid out as far as the place yet (its first page is published
            // first): the page shown stays until the one holding the place is reported ready,
            // rather than standing in with the chapter's start.
            pageIndex = min(max(engine.estimatedGlobalPage(for: place) ?? pageIndex, 0), engine.totalPages - 1)
            placeIsPending = true
            if content == nil {
                content = .loading(chapterTitle: chapterTitles[place.spineIndex], position: place)
            }
            return
        }
        showPage(page, keeping: place)
    }

    /// Shows global page `index`. `place` is kept as the reading position while the page shown
    /// is the one that holds it; a turn takes the new page's own start.
    private func showPage(_ index: Int, keeping place: CoreTextReadingPosition? = nil) {
        guard let engine else { return }
        pageIndex = index
        placeIsPending = false
        let shown = engine.pageContent(at: index)
        content = shown
        #if DEBUG
        snapshotForCheck(shown)
        #endif
        pageText = engine.spokenText(forPage: index)
        let start: CoreTextReadingPosition? = switch shown {
        case .page(_, let position), .message(_, _, let position): position
        case .loading(_, let position): position
        }
        position = place ?? start ?? engine.readingPosition(forPage: index) ?? position
        engine.updateReadingPosition(position)
        progress = engine.totalProgress(forSpine: position.spineIndex, charOffset: position.charOffset)
        layOutNeighbours(of: index)
    }

    /// The chapters either side of the page, laid out before a turn reaches them: the next one
    /// as iOS does, and the previous one from a chapter's first page, so turning back lands on
    /// its last page at once.
    private func layOutNeighbours(of index: Int) {
        guard let engine else { return }
        engine.warmUpNext(currentGlobalPage: index)
        let (spine, local) = engine.localPosition(for: index)
        guard local == 0, spine > 0, engine.choice(for: spine - 1) == nil else { return }
        Task { await engine.preloadChapter(at: spine - 1) }
    }

    /// A cache folder for each version of a picked file. The default one is named after the file
    /// alone: two books called book.epub, or a file replaced where it was, would share a chapter
    /// list.
    private static func cacheDirectory(for url: URL) throws -> URL {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let identity = [url.standardizedFileURL.path, String(values.fileSize ?? 0),
                        String(values.contentModificationDate?.timeIntervalSince1970 ?? 0)].joined(separator: "|")
        let name = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        return try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("Mac reader", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
    }

    /// The page in the system's text colours, as the app's appearance shows them when the book
    /// opens. The engine bakes the text colour into each page, so the colours are resolved here
    /// rather than left to follow the appearance.
    private static func renderSettings() -> ReaderRenderSettings {
        var text = NSColor.textColor
        var background = NSColor.textBackgroundColor
        NSApp.effectiveAppearance.performAsCurrentDrawingAppearance {
            text = NSColor.textColor.usingColorSpace(.sRGB) ?? text
            background = NSColor.textBackgroundColor.usingColorSpace(.sRGB) ?? background
        }
        var settings = ReaderRenderSettings(
            theme: "paper", textColor: text, backgroundColor: background,
            fontSize: 19, lineHeightMultiple: 1.5, lineSpacing: 0, paragraphSpacing: 8,
            letterSpacing: 0, marginH: 40, marginV: 32, footerHeight: 0,
            contentInsets: NSEdgeInsets(top: 32, left: 40, bottom: 32, right: 40)
        )
        settings.displayScale = NSScreen.main?.backingScaleFactor ?? 2
        return settings
    }
}
