import AppKit
import CryptoKit
import Observation
import YueduCoreText

/// Where a library book's place is kept: its position file (`JSONFileReadingPositionStore`, as
/// iOS keeps it) and the shelf's percentage on its record.
struct MacReadingRecord {
    let library: BookStore
    let bookID: UUID
    let positions: JSONFileReadingPositionStore
}

/// One EPUB open in a Mac reader window: the browser engine laying it out, and the place the
/// reader is at.
///
/// The place is a reading position (`spineIndex`, `charOffset`), never a page number: pages
/// move when a chapter is laid out or the window changes size, and the page shown is found
/// from the place each time.
@MainActor
@Observable
final class MacReaderSession {
    /// The book's title once it is open.
    private(set) var title = ""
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
    /// The page's colour, resolved with its text colour for the same appearance: the engine bakes
    /// the text colour into each page, so the page cannot follow the appearance on its own.
    private(set) var pageBackground = NSColor.textBackgroundColor

    @ObservationIgnored private var engine: BrowserLayoutPageEngine?
    @ObservationIgnored private var publication: PublicationSession?
    @ObservationIgnored private var opening: Task<Void, Never>?
    @ObservationIgnored private var pageIndex = 0
    /// The size the window last settled at; a layout for an older size gives way to it.
    @ObservationIgnored private var requestedSize: CGSize = .zero
    /// The appearance the page's colours were resolved for.
    @ObservationIgnored private var appearance = NSApp.effectiveAppearance
    /// The chapter a backward turn entered before all of it was laid out: once it is, the reader
    /// is on its last page, not its first.
    @ObservationIgnored private var landsOnChapterEnd: Int?
    /// The place is not laid out yet (a relayout, a chapter picked), so `pageIndex` is only an
    /// estimate (`show(_:)`).
    @ObservationIgnored private var placeIsPending = false
    /// Pages asked for and not turned yet: they are turned one at a time, each from a page known
    /// exactly (`makePendingTurns`).
    @ObservationIgnored private var pendingTurns = 0
    @ObservationIgnored private let bookID: String
    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private let record: MacReadingRecord?
    /// The window closed the book: nothing still running for it shows or saves a place.
    @ObservationIgnored private var isClosed = false
    /// A place the position file could not take, tried again when the book closes; a later place
    /// written replaces it. `written` is the book's count of places written when it failed
    /// (`placesWritten`).
    @ObservationIgnored private var unsavedPlace: (position: CoreTextReadingPosition, arrival: ReadingPositionArrival,
                                                   written: Int)?
    /// The engine from the moment the book starts opening, so a close while it opens stops it too
    /// (`engine` is set once the reader's own place can show).
    @ObservationIgnored private var laidOutBy: BrowserLayoutPageEngine?
    /// Places written to each book's position file, by any window: a place one window could not
    /// write is older than one another window wrote after it, and is not written over it.
    private static var placesWritten: [UUID: Int] = [:]
    /// This reading wrote a place, so the shelf record has a new percentage to write.
    @ObservationIgnored private var savedAPlace = false
    /// Every reader open in a window, for the app to close as it quits.
    @ObservationIgnored private static let openSessions = NSHashTable<MacReaderSession>.weakObjects()

    init(fileURL: URL, bookID: String, from start: CoreTextReadingPosition = .chapterStart(0),
         record: MacReadingRecord? = nil) {
        self.fileURL = fileURL
        self.bookID = bookID
        self.record = record
        position = start
        Self.openSessions.add(self)
    }

    /// Closes every open book, as the app quits. Their percentages are left for the app's one
    /// shelf write.
    static func closeOpenBooks() {
        for session in openSessions.allObjects { session.close(writesShelf: false) }
    }

    /// The window is closing the book, or the app is quitting. Work still running for the book
    /// stops, so it cannot save over a place saved later (the same book opened again). A place
    /// the position file refused is tried once more, and the shelf record's percentage is written
    /// now (`writesShelf`): a page turn inside a chapter moves it too little for the shelf to
    /// write it on its own.
    func close(writesShelf: Bool = true) {
        guard !isClosed else { return }
        isClosed = true
        pendingTurns = 0
        landsOnChapterEnd = nil
        opening?.cancel()
        laidOutBy?.onChapterReady = nil
        laidOutBy?.cancelPendingWork(cause: .readerTeardown)
        Self.openSessions.remove(self)
        guard let record else { return }
        if let unsaved = unsavedPlace, Self.placesWritten[record.bookID, default: 0] != unsaved.written {
            // Another window wrote a place after this one failed: that place is newer.
            unsavedPlace = nil
        }
        if let unsaved = unsavedPlace {
            if record.positions.saveNow(unsaved.position, for: record.bookID.uuidString, arrival: unsaved.arrival) {
                unsavedPlace = nil
                noteSaved(unsaved.position, in: record)
            } else {
                AppLogger.error("Mac reader's last place could not be saved", context: ["book": record.bookID.uuidString])
            }
        }
        // The percentage the shelf record already took: another window on the same book may have
        // given it a newer one than this reader shows.
        guard writesShelf, savedAPlace,
              let percentage = record.library.shelfRecord(id: record.bookID)?.currentPosition else { return }
        record.library.updatePosition(bookId: record.bookID, position: percentage, forceSave: true)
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
        guard !isClosed, let engine, size == requestedSize, size != engine.renderSize else { return }
        // The pages move: until the place is found again, a turn waits.
        placeIsPending = true
        let waitsFor = landsOnChapterEnd
        await engine.invalidateLayout(newSize: size, ensuringSpine: waitsFor ?? position.spineIndex)
        guard !isClosed, size == requestedSize else { return }
        if let waitsFor {
            // A relayout that gave way to this one may have dropped the chapter the reader waits
            // for the end of.
            placeIsPending = false
            if !engine.chapterIsLaidOut(waitsFor) { await engine.preloadChapter(at: waitsFor) }
            guard !isClosed else { return }
            chapterBecameReady(waitsFor)
        } else {
            show(position)
            makePendingTurns()
        }
    }

    /// The appearance changed (light, dark): the page is drawn again in its colours.
    func appearanceChanged(to newAppearance: NSAppearance) {
        guard newAppearance.name != appearance.name else { return }
        appearance = newAppearance
        let colors = Self.pageColors(for: newAppearance)
        pageBackground = colors.background
        // Laid-out pages keep their places; the engine redraws them in the new text colour and
        // reports it (`chapterBecameReady`).
        engine?.applyThemeChange(textColor: colors.text, backgroundColor: colors.background)
    }

    private func open(at size: CGSize, from start: CoreTextReadingPosition) async {
        do {
            let session = try await PublicationSession.open(sourceURL: fileURL,
                                                             cacheDirectory: Self.cacheDirectory(for: fileURL))
            let resource = EPUBBrowserLayoutResourceAdapter(session: session)
            let modes = await BookWritingModes.resolve(session: session, resource: resource)
            guard !isClosed else { return }
            let laidOutFor = appearance
            let colors = Self.pageColors(for: laidOutFor)
            var settings = Self.renderSettings(colors)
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
            laidOutBy = engine
            engine.writingModes = modes
            engine.onChapterReady = { [weak self] spine in self?.chapterBecameReady(spine) }
            publication = session
            title = session.bookTitle
            pageBackground = colors.background
            readsRightToLeft = modes.direction.isRTL
            chapterTitles = (0..<resource.chapterCount).map { resource.chapterTitle(at: $0) }
            await engine.start(renderSize: size, bookId: bookID)
            guard !isClosed else { return }
            #if DEBUG
            let start = Self.checkStart ?? start
            #endif
            await engine.preloadChapter(at: start.spineIndex)
            guard !isClosed else { return }
            // Only now does the session answer the engine: a chapter reported ready while the
            // book was opening would otherwise show its first page before the reader's own place.
            self.engine = engine
            if appearance.name != laidOutFor.name {
                // The appearance changed while the book opened: the page took its colour, the
                // text has to follow.
                let current = Self.pageColors(for: appearance)
                engine.applyThemeChange(textColor: current.text, backgroundColor: current.background)
            }
            show(start)
            #if DEBUG
            for _ in 0..<UserDefaults.standard.integer(forKey: "mac-turn-pages") { turn(by: 1) }
            for _ in 0..<UserDefaults.standard.integer(forKey: "mac-turn-back") { turn(by: -1) }
            #endif
        } catch {
            // Closed while it opened: what stopped it is the close.
            guard !isClosed else { return }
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
        view.pageBackground = pageBackground
        view.content = shown
        view.writeSnapshot(to: URL(fileURLWithPath: "\(path)-\(start.spineIndex)-\(start.charOffset).png"))
    }
    #endif

    /// Turns `delta` pages toward the end of the book (negative: toward its start), one page at a
    /// time and each from a page known exactly (`makePendingTurns`).
    func turn(by delta: Int) {
        guard engine != nil else { return }
        pendingTurns += delta
        makePendingTurns()
    }

    /// Opens chapter `spineIndex` at its first page.
    func openChapter(_ spineIndex: Int) async {
        guard let engine, chapterTitles.indices.contains(spineIndex) else { return }
        landsOnChapterEnd = nil
        pendingTurns = 0
        show(.chapterStart(spineIndex), arrival: .chosen)
        await engine.preloadChapter(at: spineIndex)
        if !isClosed, placeIsPending { show(position) }
    }

    /// A chapter laid out (its first page, or all of it) moves the pages after it: the page
    /// shown is found again from the place.
    private func chapterBecameReady(_ spine: Int?) {
        guard !isClosed, let engine else { return }
        if let end = landsOnChapterEnd {
            guard let last = engine.lastPageIndex(ofChapter: end) else { return }
            guard engine.chapterIsLaidOut(end) else {
                // Its first pages alone are not its end: the loading page stays, at the index
                // the chapter's end has now.
                pageIndex = last
                return
            }
            landsOnChapterEnd = nil
            showPage(last, arrival: .read)
        } else {
            show(position)
        }
        makePendingTurns()
    }

    /// What one page's turn found.
    private enum Step {
        /// The page was turned (or, back into a chapter not laid out to its end, is being).
        case turned
        /// The page it starts from, or where it lands, is not known yet; it is made when it is.
        case waits
        /// The book ends (or begins) here.
        case bookEnds
    }

    /// Turns the pages asked for, one at a time, as far as the pages are known.
    private func makePendingTurns() {
        while !isClosed, pendingTurns != 0, !placeIsPending, landsOnChapterEnd == nil {
            let direction = pendingTurns > 0 ? 1 : -1
            switch step(direction) {
            case .turned: pendingTurns -= direction
            case .waits: return
            case .bookEnds: pendingTurns = 0
            }
        }
    }

    /// Turns one page, forward (`direction` 1) or back (-1). A chapter not laid out stands as one
    /// page until it is, so a turn never crosses into or out of one on the strength of that page:
    /// a turn out of a chapter waits for the chapter's last page, and a turn back into one lands
    /// once its end is known.
    private func step(_ direction: Int) -> Step {
        guard let engine, engine.totalPages > 0 else { return .bookEnds }
        let current = engine.localPosition(for: pageIndex).spineIndex
        let target = pageIndex + direction
        guard (0..<engine.totalPages).contains(target) else {
            // The last page counted is the book's end only once its chapter is laid out.
            return direction > 0 && !engine.chapterIsLaidOut(current) ? .waits : .bookEnds
        }
        let targetSpine = engine.localPosition(for: target).spineIndex
        if targetSpine != current {
            if direction > 0, !engine.chapterIsLaidOut(current) { return .waits }
            if direction < 0, !engine.chapterIsLaidOut(targetSpine) {
                // Its first pages may be published already; its last page is where this lands.
                landsOnChapterEnd = targetSpine
                pageIndex = target
                _ = engine.pageContent(at: target)  // starts the chapter's layout if nothing has
                content = .loading(chapterTitle: chapterTitles[targetSpine], position: nil)
                pageText = chapterTitles[targetSpine]
                return .turned
            }
        }
        showPage(target, arrival: .read)
        return .turned
    }

    /// Shows the page holding `place`, or waits for it to be laid out. `arrival` says the reader
    /// came here (a chapter picked); nil is the page found again for the same place.
    private func show(_ place: CoreTextReadingPosition, arrival: ReadingPositionArrival? = nil) {
        guard let engine, engine.totalPages > 0 else { return }
        guard let page = engine.pageIndex(for: place) else {
            // The chapter is not laid out as far as the place yet (its first page is published
            // first): the page shown stays until the one holding the place is reported ready,
            // rather than standing in with the chapter's start.
            pageIndex = min(max(engine.estimatedGlobalPage(for: place) ?? pageIndex, 0), engine.totalPages - 1)
            placeIsPending = true
            position = place
            if content == nil {
                content = .loading(chapterTitle: chapterTitles[place.spineIndex], position: place)
            }
            if let arrival { save(arrival) }
            return
        }
        showPage(page, keeping: place, arrival: arrival)
    }

    /// Shows global page `index`. `place` is kept as the reading position while the page shown
    /// is the one that holds it; a turn takes the new page's own start. `arrival` saves the place.
    private func showPage(_ index: Int, keeping place: CoreTextReadingPosition? = nil,
                          arrival: ReadingPositionArrival? = nil) {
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
        if let arrival { save(arrival) }
        layOutNeighbours(of: index)
    }

    /// Writes the place to the book's position file, now (a small file, once a page), and its
    /// percentage to the shelf record, which saves on its own schedule and when the app quits. The
    /// shelf is not redrawn for it while the book is open (`close`). A place the file refuses is
    /// kept for `close` to try again, and the shelf keeps the percentage of the last place written.
    private func save(_ arrival: ReadingPositionArrival) {
        guard !isClosed, let record else { return }
        guard record.positions.saveNow(position, for: record.bookID.uuidString, arrival: arrival) else {
            unsavedPlace = (position, arrival, Self.placesWritten[record.bookID, default: 0])
            return
        }
        unsavedPlace = nil
        noteSaved(position, in: record)
    }

    /// The shelf record takes the percentage of a place the position file took.
    private func noteSaved(_ place: CoreTextReadingPosition, in record: MacReadingRecord) {
        Self.placesWritten[record.bookID, default: 0] += 1
        guard let engine else { return }
        savedAPlace = true
        record.library.updatePosition(
            bookId: record.bookID,
            position: engine.totalProgress(forSpine: place.spineIndex, charOffset: place.charOffset),
            notifyLibraryViews: false
        )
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

    /// The system's text and page colours as `appearance` shows them, in sRGB: the engine bakes
    /// the text colour into each page.
    private static func pageColors(for appearance: NSAppearance) -> (text: NSColor, background: NSColor) {
        var text = NSColor.textColor
        var background = NSColor.textBackgroundColor
        appearance.performAsCurrentDrawingAppearance {
            text = NSColor.textColor.usingColorSpace(.sRGB) ?? text
            background = NSColor.textBackgroundColor.usingColorSpace(.sRGB) ?? background
        }
        return (text, background)
    }

    private static func renderSettings(_ colors: (text: NSColor, background: NSColor)) -> ReaderRenderSettings {
        var settings = ReaderRenderSettings(
            theme: "paper", textColor: colors.text, backgroundColor: colors.background,
            fontSize: 19, lineHeightMultiple: 1.5, lineSpacing: 0, paragraphSpacing: 8,
            letterSpacing: 0, marginH: 40, marginV: 32, footerHeight: 0,
            contentInsets: NSEdgeInsets(top: 32, left: 40, bottom: 32, right: 40)
        )
        settings.displayScale = NSScreen.main?.backingScaleFactor ?? 2
        return settings
    }
}
